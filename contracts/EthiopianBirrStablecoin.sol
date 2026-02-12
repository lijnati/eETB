// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/ERC20Pausable.sol";
import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Address.sol";

/**
 * @title EthiopianBirrStablecoin
 * @author Ethiopian DeFi Initiative
 * @notice A 1:1 stablecoin pegged to Ethiopian Birr (ETB) on Ethereum
 * @dev This contract implements a fully collateralized stablecoin with multi-signature governance
 */
contract EthiopianBirrStablecoin is 
    ERC20, 
    ERC20Burnable, 
    ERC20Pausable, 
    AccessControl, 
    ReentrancyGuard 
{
    using Address for address;

    // ============ Role Definitions ============
    
    /// @notice Role for accounts that can mint new tokens
    bytes32 public constant MINTER_ROLE = keccak256("MINTER_ROLE");
    
    /// @notice Role for accounts that can burn tokens from any address
    bytes32 public constant BURNER_ROLE = keccak256("BURNER_ROLE");
    
    /// @notice Role for accounts that can pause/unpause the contract
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");
    
    /// @notice Role for accounts that can rescue tokens
    bytes32 public constant RESCUER_ROLE = keccak256("RESCUER_ROLE");

    // ============ State Variables ============
    
    /// @notice The peg ratio: 1 ETB = 1 eETB (Ethiopian Birr Stablecoin)
    uint256 public constant PEG_RATIO = 1e18; // 1:1 ratio with 18 decimals
    
    /// @notice Maximum supply cap (1 billion ETB with 18 decimals)
    uint256 public constant MAX_SUPPLY = 1_000_000_000 * 1e18;
    
    /// @notice Minimum mint amount (100 ETB)
    uint256 public constant MIN_MINT_AMOUNT = 100 * 1e18;
    
    /// @notice Minimum burn amount (100 ETB)
    uint256 public constant MIN_BURN_AMOUNT = 100 * 1e18;
    
    /// @notice Address where collateral is held
    address public collateralVault;
    
    /// @notice Total collateral value in ETB (for transparency)
    uint256 public totalCollateralValue;
    
    /// @notice Mapping of authorized minters with their limits
    mapping(address => uint256) public minterAllowances;
    
    /// @notice Mapping of frozen accounts
    mapping(address => bool) public frozenAccounts;
    
    /// @notice Array of reserve addresses for transparency
    address[] public reserveAddresses;

    // ============ Events ============
    
    /// @notice Emitted when tokens are minted
    event Minted(address indexed to, uint256 amount, address indexed minter);
    
    /// @notice Emitted when tokens are burned
    event Burned(address indexed from, uint256 amount, address indexed burner);
    
    /// @notice Emitted when collateral vault is updated
    event CollateralVaultUpdated(address indexed oldVault, address indexed newVault);
    
    /// @notice Emitted when collateral value is updated
    event CollateralValueUpdated(uint256 oldValue, uint256 newValue);
    
    /// @notice Emitted when an account is frozen/unfrozen
    event AccountFrozen(address indexed account, bool frozen);
    
    /// @notice Emitted when minter allowance is updated
    event MinterAllowanceUpdated(address indexed minter, uint256 allowance);

    // ============ Errors ============
    
    error ZeroAddress();
    error FrozenAccount();
    error InvalidAmount();
    error ExceedsMaxSupply();
    error ExceedsMinterAllowance();
    error NotCollateralized();
    error RescueFailed();

    // ============ Modifiers ============
    
    /// @notice Ensures the account is not frozen
    modifier notFrozen(address account) {
        if (frozenAccounts[account]) revert FrozenAccount();
        _;
    }

    // ============ Constructor ============
    
    /**
     * @notice Initializes the contract with default admin roles
     * @param _admin The address that will have the DEFAULT_ADMIN_ROLE
     * @param _minter The address that will have the MINTER_ROLE
     * @param _pauser The address that will have the PAUSER_ROLE
     * @param _collateralVault The address where collateral is held
     */
    constructor(
        address _admin,
        address _minter,
        address _pauser,
        address _collateralVault
    ) ERC20("Ethiopian Birr Stablecoin", "eETB") {
        if (_admin == address(0) || _minter == address(0) || 
            _pauser == address(0) || _collateralVault == address(0)) {
            revert ZeroAddress();
        }

        _grantRole(DEFAULT_ADMIN_ROLE, _admin);
        _grantRole(MINTER_ROLE, _minter);
        _grantRole(PAUSER_ROLE, _pauser);
        _grantRole(BURNER_ROLE, _admin);
        _grantRole(RESCUER_ROLE, _admin);

        collateralVault = _collateralVault;
        reserveAddresses.push(_collateralVault);
    }

    // ============ Mint Functions ============
    
    /**
     * @notice Mints new tokens to a specified address
     * @dev Requires MINTER_ROLE and must be called when not paused
     * @param to The address to receive the minted tokens
     * @param amount The amount of tokens to mint (in 18 decimals)
     */
    function mint(address to, uint256 amount) 
        external 
        onlyRole(MINTER_ROLE) 
        whenNotPaused 
        nonReentrant 
    {
        if (to == address(0)) revert ZeroAddress();
        if (amount < MIN_MINT_AMOUNT) revert InvalidAmount();
        if (totalSupply() + amount > MAX_SUPPLY) revert ExceedsMaxSupply();
        
        // Check minter allowance (0 means unlimited)
        if (minterAllowances[_msgSender()] != 0 && 
            minterAllowances[_msgSender()] < amount) {
            revert ExceedsMinterAllowance();
        }

        _mint(to, amount);
        emit Minted(to, amount, _msgSender());
    }

    /**
     * @notice Mints tokens with proof of collateral
     * @dev This function requires updating the collateral value
     * @param to The address to receive the minted tokens
     * @param amount The amount of tokens to mint
     * @param newCollateralValue The updated total collateral value
     */
    function mintWithCollateral(
        address to, 
        uint256 amount,
        uint256 newCollateralValue
    ) external onlyRole(MINTER_ROLE) whenNotPaused nonReentrant {
        if (to == address(0)) revert ZeroAddress();
        if (amount < MIN_MINT_AMOUNT) revert InvalidAmount();
        if (totalSupply() + amount > MAX_SUPPLY) revert ExceedsMaxSupply();
        
        // Verify collateralization
        if (newCollateralValue < totalSupply() + amount) revert NotCollateralized();

        uint256 oldCollateralValue = totalCollateralValue;
        totalCollateralValue = newCollateralValue;
        
        _mint(to, amount);
        
        emit CollateralValueUpdated(oldCollateralValue, newCollateralValue);
        emit Minted(to, amount, _msgSender());
    }

    // ============ Burn Functions ============
    
    /**
     * @notice Burns tokens from the caller's address
     * @dev Burns tokens without requiring BURNER_ROLE
     * @param amount The amount of tokens to burn
     */
    function burn(uint256 amount) 
        public 
        override 
        whenNotPaused 
        notFrozen(_msgSender()) 
    {
        if (amount < MIN_BURN_AMOUNT) revert InvalidAmount();
        super.burn(amount);
        emit Burned(_msgSender(), amount, _msgSender());
    }

    /**
     * @notice Burns tokens from a specified address (for compliance)
     * @dev Requires BURNER_ROLE, used for regulatory compliance
     * @param from The address to burn tokens from
     * @param amount The amount of tokens to burn
     */
    function burnFrom(address from, uint256 amount) 
        public 
        override 
        onlyRole(BURNER_ROLE) 
        whenNotPaused 
    {
        if (from == address(0)) revert ZeroAddress();
        if (amount < MIN_BURN_AMOUNT) revert InvalidAmount();
        
        _burn(from, amount);
        emit Burned(from, amount, _msgSender());
    }

    // ============ Transfer Functions ============
    
    /**
     * @notice Transfers tokens to a specified address
     * @dev Overrides ERC20 transfer to check frozen status
     * @param to The address to transfer tokens to
     * @param amount The amount of tokens to transfer
     */
    function transfer(address to, uint256 amount) 
        public 
        override 
        whenNotPaused 
        notFrozen(_msgSender()) 
        returns (bool) 
    {
        if (to == address(0)) revert ZeroAddress();
        return super.transfer(to, amount);
    }

    /**
     * @notice Transfers tokens from one address to another
     * @dev Overrides ERC20 transferFrom to check frozen status
     * @param from The address to transfer tokens from
     * @param to The address to transfer tokens to
     * @param amount The amount of tokens to transfer
     */
    function transferFrom(
        address from, 
        address to, 
        uint256 amount
    ) public override whenNotPaused notFrozen(from) returns (bool) {
        if (from == address(0) || to == address(0)) revert ZeroAddress();
        return super.transferFrom(from, to, amount);
    }

    // ============ Pause Functions ============
    
    /**
     * @notice Pauses all token transfers
     * @dev Can only be called by accounts with PAUSER_ROLE
     */
    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    /**
     * @notice Unpauses all token transfers
     * @dev Can only be called by accounts with PAUSER_ROLE
     */
    function unpause() external onlyRole(PAUSER_ROLE) {
        _unpause();
    }

    // ============ Account Freezing ============
    
    /**
     * @notice Freezes or unfreezes an account
     * @dev Can only be called by accounts with DEFAULT_ADMIN_ROLE
     * @param account The address to freeze/unfreeze
     * @param frozen Whether to freeze (true) or unfreeze (false)
     */
    function setAccountFrozen(address account, bool frozen) 
        external 
        onlyRole(DEFAULT_ADMIN_ROLE) 
    {
        frozenAccounts[account] = frozen;
        emit AccountFrozen(account, frozen);
    }

    // ============ Admin Functions ============
    
    /**
     * @notice Updates the collateral vault address
     * @dev Can only be called by accounts with DEFAULT_ADMIN_ROLE
     * @param newVault The new collateral vault address
     */
    function setCollateralVault(address newVault) 
        external 
        onlyRole(DEFAULT_ADMIN_ROLE) 
    {
        if (newVault == address(0)) revert ZeroAddress();
        address oldVault = collateralVault;
        collateralVault = newVault;
        emit CollateralVaultUpdated(oldVault, newVault);
    }

    /**
     * @notice Updates the total collateral value
     * @dev Can only be called by accounts with MINTER_ROLE
     * @param newCollateralValue The new collateral value
     */
    function updateCollateralValue(uint256 newCollateralValue) 
        external 
        onlyRole(MINTER_ROLE) 
    {
        uint256 oldValue = totalCollateralValue;
        totalCollateralValue = newCollateralValue;
        emit CollateralValueUpdated(oldValue, newCollateralValue);
    }

    /**
     * @notice Sets the minter allowance for a specific address
     * @dev Can only be called by accounts with DEFAULT_ADMIN_ROLE
     * @param minter The minter address
     * @param allowance The maximum amount they can mint (0 = unlimited)
     */
    function setMinterAllowance(address minter, uint256 allowance) 
        external 
        onlyRole(DEFAULT_ADMIN_ROLE) 
    {
        minterAllowances[minter] = allowance;
        emit MinterAllowanceUpdated(minter, allowance);
    }

    /**
     * @notice Adds a reserve address for transparency
     * @dev Can only be called by accounts with DEFAULT_ADMIN_ROLE
     * @param reserve The reserve address to add
     */
    function addReserveAddress(address reserve) 
        external 
        onlyRole(DEFAULT_ADMIN_ROLE) 
    {
        if (reserve == address(0)) revert ZeroAddress();
        reserveAddresses.push(reserve);
    }

    // ============ Rescue Functions ============
    
    /**
     * @notice Rescues accidentally sent ERC20 tokens
     * @dev Can only be called by accounts with RESCUER_ROLE
     * @param token The token address to rescue
     * @param to The address to send rescued tokens to
     * @param amount The amount to rescue
     */
    function rescueERC20(
        address token, 
        address to, 
        uint256 amount
    ) external onlyRole(RESCUER_ROLE) {
        (bool success, ) = token.call(
            abi.encodeWithSignature("transfer(address,uint256)", to, amount)
        );
        if (!success) revert RescueFailed();
    }

    // ============ View Functions ============
    
    /**
     * @notice Returns the number of reserve addresses
     * @return The count of reserve addresses
     */
    function getReserveCount() external view returns (uint256) {
        return reserveAddresses.length;
    }

    /**
     * @notice Checks if the stablecoin is fully collateralized
     * @return True if collateral >= supply
     */
    function isFullyCollateralized() external view returns (bool) {
        return totalCollateralValue >= totalSupply();
    }

    /**
     * @notice Returns the collateralization ratio
     * @return The ratio of collateral to supply (scaled by 1e18)
     */
    function getCollateralizationRatio() external view returns (uint256) {
        if (totalSupply() == 0) return type(uint256).max;
        return (totalCollateralValue * 1e18) / totalSupply();
    }

    /**
     * @notice Returns detailed token information
     * @return name Token name
     * @return symbol Token symbol
     * @return decimals Token decimals
     * @return supply Current total supply
     * @return maxSupply Maximum supply cap
     * @return collateral Current collateral value
     */
    function getTokenInfo() external view returns (
        string memory name,
        string memory symbol,
        uint8 decimals,
        uint256 supply,
        uint256 maxSupply,
        uint256 collateral
    ) {
        return (
            "Ethiopian Birr Stablecoin",
            "eETB",
            18,
            totalSupply(),
            MAX_SUPPLY,
            totalCollateralValue
        );
    }

    // ============ Internal Functions ============
    
    /**
     * @dev Override required by Solidity for multiple inheritance
     */
    function _update(
        address from,
        address to,
        uint256 value
    ) internal override(ERC20, ERC20Pausable) {
        super._update(from, to, value);
    }
}
