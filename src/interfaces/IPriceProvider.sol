// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

/// @title IPriceProvider
/// @notice Shared oracle that derives pair prices from per-token USD feeds.
interface IPriceProvider {
    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------

    /// @notice Emitted when a token feed is registered or updated.
    event FeedRegistered(address indexed token, address indexed feed, uint32 stalenessThreshold);
    /// @notice Emitted when a token feed is removed.
    event FeedRemoved(address indexed token);

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    /// @notice Raised when a price is requested for a token with no configured feed.
    error FeedNotRegistered(address token);
    /// @notice Raised when a feed update is older than the configured threshold.
    error StalePrice(address token, uint256 updatedAt, uint256 threshold);
    /// @notice Raised when a feed answer is non-positive.
    error InvalidPrice(address token, int256 answer);
    /// @notice Raised when a feed address is not flagged as an official Chainlink feed proxy.
    error UnofficialFeed(address feed);
    /// @notice Raised when a zero address is supplied where non-zero is required.
    error ZeroAddress();
    /// @notice Raised when a zero staleness threshold is supplied.
    error ZeroStalenessThreshold();

    // -------------------------------------------------------------------------
    // Read functions
    // -------------------------------------------------------------------------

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

    // -------------------------------------------------------------------------
    // Write functions
    // -------------------------------------------------------------------------

    /// @notice Register or update a Chainlink USD feed for a token.
    /// @param token ERC-20 token address.
    /// @param feed Chainlink AggregatorV3 feed address (token/USD).
    /// @param stalenessThreshold Maximum acceptable feed age in seconds.
    function registerFeed(
        address token,
        address feed,
        uint32 stalenessThreshold
    ) external;

    /// @notice Remove a token feed.
    /// @param token ERC-20 token address.
    function removeFeed(
        address token
    ) external;
}
