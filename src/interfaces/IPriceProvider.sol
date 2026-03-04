// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

/// @title IPriceProvider
/// @notice Shared oracle that derives pair prices from per-token USD feeds.
interface IPriceProvider {
    /// @notice Returns the price of 1 whole unit of `tokenOut` denominated in `tokenIn`, with 18-decimal precision.
    /// @dev   For AVAX/USDC at $50: returns 50e18. For USDC/AVAX: returns 0.02e18.
    /// @param tokenIn  The quote currency (e.g. USDC).
    /// @param tokenOut The token being priced (e.g. AVAX).
    /// @return price 18-decimal price.
    function getPrice(
        address tokenIn,
        address tokenOut
    ) external view returns (uint256 price);

    /// @notice Returns the USD value of 1 whole unit of `token`, normalised to 18 decimals.
    /// @dev   For AVAX at $50: returns 50e18. For USDC at $1: returns 1e18.
    /// @param token ERC-20 token address.
    /// @return usdPrice 18-decimal USD price per whole token unit.
    function getUsdPrice(
        address token
    ) external view returns (uint256 usdPrice);

    /// @notice Returns true when `token` has a registered feed config.
    /// @param token ERC-20 token address.
    /// @return registered True if a feed address is configured for `token`.
    function isFeedRegistered(
        address token
    ) external view returns (bool registered);
}
