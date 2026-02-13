// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/security/Pausable.sol";

/**
 * @title EthiopianBirrVault
 * @notice Collateral vault for the Ethiopian Birr Stablecoin
 * @dev Manages collateral deposits and withdrawals with multi-sig governance
 */
contract EthiopianBirrVault is AccessControl, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    // ============ Role Definitions ============
    
    bytes32 public constant VAULT_MANAGER_ROLE = keccak256("VAULT_MANAGER_ROLE");
    bytes32 public constant COLLATERAL_MANAGER_ROLE = keccak256("COLLATERAL_MANAGER_ROLE");

    // ============ State Variables ============
    
    /// @notice The eETB token contract
    IERC20 public immutable eETBToken;
    
    /// @notice Supported collateral tokens (e.g., USDC, USDT, DAI)
    mapping(address => bool) public supportedCollateral;
    
    /// @notice Collateral token addresses
    address[] public collateralTokens;
    
    /// @notice Total collateral deposited per token
    mapping(address => uint256) public totalCollateralDeposited;
    
    /// @notice User collateral balances per token
    mapping(address => mapping(address => uint256)) public userCollateral;
    
    /// @notice Minimum collateral ratio (e.g., 110% = 110)
    uint256 public minCollateralRatio = 110;
    
    /// @notice Treasury address for fees
    address public treasury;
    
    /// @notice Deposit fee in basis points (100 = 1%)
    uint256 public depositFeeBps = 10; // 0.1%
    
    /// @notice Withdrawal fee in basis points
    uint256 public withdrawalFeeBps = 10; // 0.1%

    // ============ Events ============
    
    event CollateralDeposited(
        address indexed user,
        address indexed token,
        uint256 amount,
        uint256 fee
    );
    
    event CollateralWithdrawn(
        address indexed user,
        address indexed token,
        uint256 amount,
        uint256 fee
    );
    
    event CollateralTokenAdded(address indexed token);
    
    event CollateralTokenRemoved(address indexed token);
    
    event FeesUpdated(uint256 depositFee, uint256 withdrawalFee);
    
    event TreasuryUpdated(address indexed newTreasury);

    // ============ Errors ============
    
    error UnsupportedCollateral();
    error InsufficientCollateral();
    error InvalidRatio();
    error ZeroAmount();

    // ============ Constructor ============
    
    constructor(
        address _eETBToken,
        address _admin,
        address _treasury
    ) {
        eETBToken = IERC20(_eETBToken);
        treasury = _treasury;
        
        _grantRole(DEFAULT_ADMIN_ROLE, _admin);
        _grantRole(VAULT_MANAGER_ROLE, _admin);
        _grantRole(COLLATERAL_MANAGER_ROLE, _admin);
    }

    // ============ Collateral Management ============
    
    /**
     * @notice Deposits collateral and optionally mints eETB
     * @param token The collateral token address
     * @param amount The amount to deposit
     */
    function depositCollateral(
        address token,
        uint256 amount
    ) external whenNotPaused nonReentrant {
        if (!supportedCollateral[token]) revert UnsupportedCollateral();
        if (amount == 0) revert ZeroAmount();

        // Calculate fee
        uint256 fee = (amount * depositFeeBps) / 10000;
        uint256 depositAmount = amount - fee;

        // Transfer collateral from user
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
        
        // Update balances
        userCollateral[msg.sender][token] += depositAmount;
        totalCollateralDeposited[token] += depositAmount;

        // Transfer fee to treasury
        if (fee > 0) {
            IERC20(token).safeTransfer(treasury, fee);
        }

        emit CollateralDeposited(msg.sender, token, depositAmount, fee);
    }

    /**
     * @notice Withdraws collateral
     * @param token The collateral token address
     * @param amount The amount to withdraw
     */
    function withdrawCollateral(
        address token,
        uint256 amount
    ) external whenNotPaused nonReentrant {
        if (!supportedCollateral[token]) revert UnsupportedCollateral();
        if (amount == 0) revert ZeroAmount();
        if (userCollateral[msg.sender][token] < amount) revert InsufficientCollateral();

        // Calculate fee
        uint256 fee = (amount * withdrawalFeeBps) / 10000;
        uint256 withdrawAmount = amount - fee;

        // Update balances
        userCollateral[msg.sender][token] -= amount;
        totalCollateralDeposited[token] -= amount;

        // Transfer collateral to user
        IERC20(token).safeTransfer(msg.sender, withdrawAmount);
        
        // Transfer fee to treasury
        if (fee > 0) {
            IERC20(token).safeTransfer(treasury, fee);
        }

        emit CollateralWithdrawn(msg.sender, token, withdrawAmount, fee);
    }

    // ============ Admin Functions ============
    
    /**
     * @notice Adds a new supported collateral token
     * @param token The token address to add
     */
    function addCollateralToken(address token) 
        external 
        onlyRole(COLLATERAL_MANAGER_ROLE) 
    {
        if (!supportedCollateral[token]) {
            supportedCollateral[token] = true;
            collateralTokens.push(token);
            emit CollateralTokenAdded(token);
        }
    }

    /**
     * @notice Removes a supported collateral token
     * @param token The token address to remove
     */
    function removeCollateralToken(address token) 
        external 
        onlyRole(COLLATERAL_MANAGER_ROLE) 
    {
        supportedCollateral[token] = false;
        emit CollateralTokenRemoved(token);
    }

    /**
     * @notice Updates the fee rates
     * @param _depositFeeBps New deposit fee in basis points
     * @param _withdrawalFeeBps New withdrawal fee in basis points
     */
    function setFees(uint256 _depositFeeBps, uint256 _withdrawalFeeBps) 
        external 
        onlyRole(VAULT_MANAGER_ROLE) 
    {
        if (_depositFeeBps > 1000 || _withdrawalFeeBps > 1000) revert InvalidRatio();
        depositFeeBps = _depositFeeBps;
        withdrawalFeeBps = _withdrawalFeeBps;
        emit FeesUpdated(_depositFeeBps, _withdrawalFeeBps);
    }

    /**
     * @notice Updates the treasury address
     * @param _treasury New treasury address
     */
    function setTreasury(address _treasury) 
        external 
        onlyRole(DEFAULT_ADMIN_ROLE) 
    {
        treasury = _treasury;
        emit TreasuryUpdated(_treasury);
    }

    /**
     * @notice Updates minimum collateral ratio
     * @param _ratio New ratio (e.g., 110 = 110%)
     */
    function setMinCollateralRatio(uint256 _ratio) 
        external 
        onlyRole(VAULT_MANAGER_ROLE) 
    {
        if (_ratio < 100) revert InvalidRatio();
        minCollateralRatio = _ratio;
    }

    /**
     * @notice Pauses vault operations
     */
    function pause() external onlyRole(VAULT_MANAGER_ROLE) {
        _pause();
    }

    /**
     * @notice Unpauses vault operations
     */
    function unpause() external onlyRole(VAULT_MANAGER_ROLE) {
        _unpause();
    }

    // ============ View Functions ============
    
    /**
     * @notice Returns all supported collateral tokens
     */
    function getCollateralTokens() external view returns (address[] memory) {
        return collateralTokens;
    }

    /**
     * @notice Returns user's collateral info
     * @param user The user address
     * @param token The collateral token
     */
    function getUserCollateral(
        address user, 
        address token
    ) external view returns (uint256) {
        return userCollateral[user][token];
    }

    /**
     * @notice Returns vault statistics
     */
    function getVaultStats() external view returns (
        uint256 totalCollateralCount,
        uint256[] memory collateralBalances
    ) {
        totalCollateralCount = collateralTokens.length;
        collateralBalances = new uint256[](collateralTokens.length);
        
        for (uint256 i = 0; i < collateralTokens.length; i++) {
            collateralBalances[i] = totalCollateralDeposited[collateralTokens[i]];
        }
    }
}
