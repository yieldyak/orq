// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

/// @title IQBookRouter
/// @notice External interface for qBook market discovery, quoting, and swaps.
interface IQBookRouter {
    // -------------------------------------------------------------------------
    // Types
    // -------------------------------------------------------------------------

    struct MarketInfo {
        /// @notice tokenOut for this market (what takers receive / makers deposit).
        address tokenOut;
        /// @notice tokenIn for this market (what takers pay / makers claim).
        address tokenIn;
        /// @notice Deployed Market contract address.
        address market;
    }

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    error MarketNotFound(address tokenIn, address tokenOut);
    error InsufficientOutput(uint256 received, uint256 minAmountOut);
    error InvalidAddress();

    // -------------------------------------------------------------------------
    // Read functions
    // -------------------------------------------------------------------------

    /// @notice The MarketFactory used as the source of truth for market registry.
    function FACTORY() external view returns (address);

    /// @notice Total number of markets deployed by the factory.
    function marketsLength() external view returns (uint256);

    /// @notice Returns info for all markets deployed by the factory.
    function getAllMarkets() external view returns (MarketInfo[] memory info);

    /// @notice Resolve the market for a (tokenIn, tokenOut) pair.
    /// @param tokenIn Token takers pay.
    /// @param tokenOut Token makers deposit / takers receive.
    /// @return market Market address, or address(0) if none exists.
    function getMarket(
        address tokenIn,
        address tokenOut
    ) external view returns (address market);

    /// @notice Quote a swap of `amountIn` tokenIn for tokenOut.
    /// @param tokenIn Token takers pay.
    /// @param tokenOut Token makers deposit / takers receive.
    /// @param amountIn Amount of tokenIn to swap.
    /// @return amountOut Expected tokenOut output (after fee).
    /// @return fee Fee deducted in tokenOut units.
    function quote(
        address tokenIn,
        address tokenOut,
        uint256 amountIn
    ) external view returns (uint256 amountOut, uint256 fee);

    // -------------------------------------------------------------------------
    // Write functions
    // -------------------------------------------------------------------------

    /// @notice Swap `amountIn` of tokenIn for tokenOut.
    /// @param tokenIn Token to pay.
    /// @param tokenOut Token to receive.
    /// @param amountIn Amount of tokenIn to pay.
    /// @param minAmountOut Minimum acceptable tokenOut output (slippage guard).
    /// @param receiver Address to receive tokenOut.
    /// @return amountOut Actual tokenOut received.
    function swap(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 minAmountOut,
        address receiver
    ) external returns (uint256 amountOut);
}
