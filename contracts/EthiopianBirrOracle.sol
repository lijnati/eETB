// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/security/Pausable.sol";

/**
 * @title EthiopianBirrOracle
 * @notice Price oracle for Ethiopian Birr (ETB) exchange rate
 * @dev Provides ETB/USD exchange rate with multiple data sources and aggregation
 */
contract EthiopianBirrOracle is AccessControl, Pausable {
    
    // ============ Role Definitions ============
    
    bytes32 public constant ORACLE_UPDATER_ROLE = keccak256("ORACLE_UPDATER_ROLE");
    bytes32 public constant ORACLE_ADMIN_ROLE = keccak256("ORACLE_ADMIN_ROLE");

    // ============ Constants ============
    
    /// @notice Decimals for price data (8 decimals like Chainlink)
    uint8 public constant DECIMALS = 8;
    
    /// @notice Maximum price age before stale (1 hour)
    uint256 public constant MAX_PRICE_AGE = 1 hours;
    
    /// @notice Maximum deviation from previous price (50%)
    uint256 public constant MAX_DEVIATION = 50;

    // ============ State Variables ============
    
    /// @notice Current ETB/USD price (1 ETB = X USD)
    uint256 public currentPrice;
    
    /// @notice Timestamp of last price update
    uint256 public lastUpdateTime;
    
    /// @notice Previous price for deviation check
    uint256 public previousPrice;
    
    /// @notice Price sources (e.g., Central Bank, Commercial Banks, Forex)
    mapping(address => bool) public authorizedSources;
    
    /// @notice Price submissions from different sources
    struct PriceSubmission {
        uint256 price;
        uint256 timestamp;
        bool exists;
    }
    
    mapping(address => PriceSubmission) public priceSubmissions;
    
    /// @notice Number of required sources for price validation
    uint256 public requiredSources = 3;
    
    /// @notice List of authorized sources
    address[] public sourceList;
    
    /// @notice Heartbeat interval for automatic updates
    uint256 public heartbeatInterval = 30 minutes;

    // ============ Events ============
    
    event PriceUpdated(uint256 newPrice, uint256 oldPrice, uint256 timestamp);
    event SourceAdded(address indexed source);
    event SourceRemoved(address indexed source);
    event RequiredSourcesUpdated(uint256 newCount);

    // ============ Errors ============
    
    error UnauthorizedSource();
    error StalePrice();
    error InvalidPrice();
    error InsufficientSources();
    error ExcessiveDeviation();

    // ============ Constructor ============
    
    constructor(
        address _admin,
        uint256 _initialPrice
    ) {
        _grantRole(DEFAULT_ADMIN_ROLE, _admin);
        _grantRole(ORACLE_UPDATER_ROLE, _admin);
        _grantRole(ORACLE_ADMIN_ROLE, _admin);
        
        currentPrice = _initialPrice;
        previousPrice = _initialPrice;
        lastUpdateTime = block.timestamp;
    }

    // ============ Price Update Functions ============
    
    /**
     * @notice Submits a price from an authorized source
     * @param price The submitted price (8 decimals)
     */
    function submitPrice(uint256 price) 
        external 
        onlyRole(ORACLE_UPDATER_ROLE) 
        whenNotPaused 
    {
        if (price == 0) revert InvalidPrice();
        
        // Store submission
        priceSubmissions[msg.sender] = PriceSubmission({
            price: price,
            timestamp: block.timestamp,
            exists: true
        });
        
        // Try to aggregate and update
        _tryAggregatePrice();
    }

    /**
     * @notice Forces a price update (admin only, for emergencies)
     * @param price The new price
     */
    function forceUpdatePrice(uint256 price) 
        external 
        onlyRole(ORACLE_ADMIN_ROLE) 
    {
        if (price == 0) revert InvalidPrice();
        
        uint256 oldPrice = currentPrice;
        previousPrice = oldPrice;
        currentPrice = price;
        lastUpdateTime = block.timestamp;
        
        emit PriceUpdated(price, oldPrice, block.timestamp);
    }

    // ============ View Functions ============
    
    /**
     * @notice Gets the current price with freshness check
     * @return price Current ETB/USD price
     * @return timestamp Last update timestamp
     */
    function getPrice() external view returns (uint256 price, uint256 timestamp) {
        if (block.timestamp - lastUpdateTime > MAX_PRICE_AGE) {
            revert StalePrice();
        }
        return (currentPrice, lastUpdateTime);
    }

    /**
     * @notice Gets the price without freshness check
     * @return price Current ETB/USD price
     */
    function getLatestPrice() external view returns (uint256) {
        return currentPrice;
    }

    /**
     * @notice Checks if the price is fresh
     * @return True if price is within acceptable age
     */
    function isPriceFresh() external view returns (bool) {
        return block.timestamp - lastUpdateTime <= MAX_PRICE_AGE;
    }

    /**
     * @notice Converts ETB amount to USD equivalent
     * @param etbAmount Amount in ETB (18 decimals)
     * @return usdAmount Equivalent USD amount (18 decimals)
     */
    function convertETBtoUSD(uint256 etbAmount) external view returns (uint256) {
        if (block.timestamp - lastUpdateTime > MAX_PRICE_AGE) {
            revert StalePrice();
        }
        // Price is in 8 decimals, ETB amount is in 18 decimals
        // Result: etbAmount * price / 10^8
        return (etbAmount * currentPrice) / (10 ** DECIMALS);
    }

    /**
     * @notice Converts USD amount to ETB equivalent
     * @param usdAmount Amount in USD (18 decimals)
     * @return etbAmount Equivalent ETB amount (18 decimals)
     */
    function convertUSDtoETB(uint256 usdAmount) external view returns (uint256) {
        if (block.timestamp - lastUpdateTime > MAX_PRICE_AGE) {
            revert StalePrice();
        }
        if (currentPrice == 0) revert InvalidPrice();
        // USD amount is in 18 decimals, price is in 8 decimals
        // Result: usdAmount * 10^8 / price
        return (usdAmount * (10 ** DECIMALS)) / currentPrice;
    }

    /**
     * @notice Gets round data for compatibility with Chainlink
     */
    function latestRoundData() external view returns (
        uint80 roundId,
        int256 answer,
        uint256 startedAt,
        uint256 updatedAt,
        uint80 answeredInRound
    ) {
        if (block.timestamp - lastUpdateTime > MAX_PRICE_AGE) {
            revert StalePrice();
        }
        
        return (
            1, // roundId
            int256(currentPrice), // answer
            lastUpdateTime, // startedAt
            lastUpdateTime, // updatedAt
            1 // answeredInRound
        );
    }

    // ============ Admin Functions ============
    
    /**
     * @notice Adds an authorized price source
     * @param source The source address
     */
    function addSource(address source) external onlyRole(ORACLE_ADMIN_ROLE) {
        if (!authorizedSources[source]) {
            authorizedSources[source] = true;
            sourceList.push(source);
            emit SourceAdded(source);
        }
    }

    /**
     * @notice Removes an authorized price source
     * @param source The source address
     */
    function removeSource(address source) external onlyRole(ORACLE_ADMIN_ROLE) {
        authorizedSources[source] = false;
        emit SourceRemoved(source);
    }

    /**
     * @notice Updates the required number of sources
     * @param count New required source count
     */
    function setRequiredSources(uint256 count) 
        external 
        onlyRole(ORACLE_ADMIN_ROLE) 
    {
        requiredSources = count;
        emit RequiredSourcesUpdated(count);
    }

    /**
     * @notice Updates the heartbeat interval
     * @param interval New interval in seconds
     */
    function setHeartbeatInterval(uint256 interval) 
        external 
        onlyRole(ORACLE_ADMIN_ROLE) 
    {
        heartbeatInterval = interval;
    }

    /**
     * @notice Pauses oracle operations
     */
    function pause() external onlyRole(ORACLE_ADMIN_ROLE) {
        _pause();
    }

    /**
     * @notice Unpauses oracle operations
     */
    function unpause() external onlyRole(ORACLE_ADMIN_ROLE) {
        _unpause();
    }

    // ============ Internal Functions ============
    
    /**
     * @dev Attempts to aggregate prices from multiple sources
     */
    function _tryAggregatePrice() internal {
        uint256 validCount = 0;
        uint256 totalPrice = 0;
        
        for (uint256 i = 0; i < sourceList.length; i++) {
            PriceSubmission memory submission = priceSubmissions[sourceList[i]];
            
            // Check if submission is recent (within heartbeat)
            if (submission.exists && 
                block.timestamp - submission.timestamp <= heartbeatInterval) {
                validCount++;
                totalPrice += submission.price;
            }
        }
        
        // Only update if we have enough sources
        if (validCount >= requiredSources) {
            uint256 newPrice = totalPrice / validCount;
            
            // Check deviation from previous price
            uint256 deviation = _calculateDeviation(newPrice, previousPrice);
            if (deviation > MAX_DEVIATION) {
                revert ExcessiveDeviation();
            }
            
            uint256 oldPrice = currentPrice;
            previousPrice = oldPrice;
            currentPrice = newPrice;
            lastUpdateTime = block.timestamp;
            
            emit PriceUpdated(newPrice, oldPrice, block.timestamp);
        }
    }

    /**
     * @dev Calculates percentage deviation between two prices
     */
    function _calculateDeviation(
        uint256 newPrice, 
        uint256 oldPrice
    ) internal pure returns (uint256) {
        if (oldPrice == 0) return 0;
        
        uint256 diff;
        if (newPrice > oldPrice) {
            diff = newPrice - oldPrice;
        } else {
            diff = oldPrice - newPrice;
        }
        
        return (diff * 100) / oldPrice;
    }
}
