// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

/// @title IMarketFactory
/// @notice External interface for market deployment and market-level admin controls.
interface IMarketFactory {
    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------

    /// @notice Emitted when a new market is deployed for a token pair.
    event MarketDeployed(address indexed market, address indexed tokenOut, address indexed tokenIn);

    /// @notice Emitted when the global fee collector is updated.
    event FeeCollectorUpdated(address oldValue, address newValue);

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    error InvalidAddress();
    error FeeTooHigh(uint256 fee, uint256 maxFee);
    error MarketAlreadyExists(address tokenIn, address tokenOut);
    error PriceFeedNotRegistered(address token);
    error NotADeployedMarket(address market);
    error NoChange();

    // -------------------------------------------------------------------------
    // Read functions
    // -------------------------------------------------------------------------

    /// @notice Upper bound on swap fee (factory-level guardrail).
    function MAX_SWAP_FEE() external view returns (uint256);

    /// @notice Price provider used by markets deployed from this factory.
    function PRICE_PROVIDER() external view returns (address);

    /// @notice The address that receives swap fees across all markets.
    function feeCollector() external view returns (address);

    /// @notice Number of markets deployed by this factory.
    function deployedMarketsLength() external view returns (uint256);

    /// @notice Returns the deployed market for a token pair.
    /// @param tokenIn The token takers pay and makers claim.
    /// @param tokenOut The token makers deposit and takers receive.
    /// @return market Deployed market address, or zero address if not deployed.
    function getMarket(
        address tokenIn,
        address tokenOut
    ) external view returns (address market);

    /// @notice Returns the deployed market address at `index`.
    function markets(
        uint256 index
    ) external view returns (address);

    /// @notice Returns the deployed market for (`tokenIn`, `tokenOut`), or zero address.
    function marketByPair(
        address tokenIn,
        address tokenOut
    ) external view returns (address market);

    /// @notice Returns true when `market` was deployed by this factory.
    function isDeployedMarket(
        address market
    ) external view returns (bool);

    // -------------------------------------------------------------------------
    // Write functions
    // -------------------------------------------------------------------------

    /// @notice Deploy a new market for a token pair.
    /// @param tokenIn Token takers pay and makers claim.
    /// @param tokenOut Token makers deposit and takers receive.
    /// @param swapFee Fee in FEE_DIVISOR units (100 = 1 BIP).
    /// @param minOrderValue Minimum order value in USD (18 decimals, 0 disables check).
    /// @return market The deployed market address.
    function deployMarket(
        address tokenIn,
        address tokenOut,
        uint256 swapFee,
        uint256 minOrderValue
    ) external returns (address market);

    /// @notice Update the global fee collector.
    /// @param newCollector New fee collector address.
    function updateFeeCollector(
        address newCollector
    ) external;

    /// @notice Update swap fee on a deployed market.
    /// @param market Deployed market address.
    /// @param newFee New fee in FEE_DIVISOR units.
    function setMarketSwapFee(
        address market,
        uint256 newFee
    ) external;

    /// @notice Update minimum order value on a deployed market.
    /// @param market Deployed market address.
    /// @param newValue New minimum order value in USD (18 decimals).
    function setMarketMinOrderValue(
        address market,
        uint256 newValue
    ) external;

    /// @notice Enable or disable order placement on a deployed market.
    /// @param market Deployed market address.
    /// @param enabled True to enable orders, false to disable.
    function setMarketOrdersEnabled(
        address market,
        bool enabled
    ) external;

    /// @notice Enable or disable swapping on a deployed market.
    /// @param market Deployed market address.
    /// @param enabled True to enable swaps, false to disable.
    function setMarketSwapEnabled(
        address market,
        bool enabled
    ) external;
}
