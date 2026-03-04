// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import { Ownable2Step, Ownable } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { IPriceProvider } from "./interfaces/IPriceProvider.sol";

/// @dev Minimal subset of AggregatorV3Interface used by PriceProvider.
interface IChainlinkFeed {
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);

    function decimals() external view returns (uint8);
}

/// @dev Minimal Chainlink Flags registry interface used for feed authenticity checks.
interface IChainlinkFlags {
    function getFlag(
        address subject
    ) external view returns (bool);
}

/// @title ChainlinkPriceProvider
/// @notice Shared oracle that derives pair prices from per-token Chainlink USD feeds.
/// @dev    All Markets call getPrice(tokenIn, tokenOut) to obtain a 18-decimal pair price.
///         Cross-rates are computed as: price(A/B) = feed(A/USD) / feed(B/USD).
///         This avoids deploying per-market oracle adapters.
contract ChainlinkPriceProvider is IPriceProvider, Ownable2Step {
    // -------------------------------------------------------------------------
    // Types
    // -------------------------------------------------------------------------

    struct FeedConfig {
        /// @dev Chainlink aggregator address.
        IChainlinkFeed feed;
        /// @dev Maximum age of the feed answer before it is considered stale (seconds).
        uint32 stalenessThreshold;
    }

    // -------------------------------------------------------------------------
    // State
    // -------------------------------------------------------------------------

    /// @notice Per-token USD feed configuration.
    mapping(address token => FeedConfig config) public feeds;
    /// @notice Chainlink Flags registry used to verify registered feed authenticity.
    IChainlinkFlags public immutable FLAGS_REGISTRY;

    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------

    event FeedRegistered(address indexed token, address indexed feed, uint32 stalenessThreshold);
    event FeedRemoved(address indexed token);

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    error FeedNotRegistered(address token);
    error StalePrice(address token, uint256 updatedAt, uint256 threshold);
    error InvalidPrice(address token, int256 answer);
    error UnofficialFeed(address feed);
    error ZeroAddress();
    error ZeroStalenessThreshold();

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------

    constructor(
        address owner,
        address flagsRegistry_
    ) Ownable(owner) {
        if (flagsRegistry_ == address(0)) revert ZeroAddress();
        FLAGS_REGISTRY = IChainlinkFlags(flagsRegistry_);
    }

    // -------------------------------------------------------------------------
    // External — read
    // -------------------------------------------------------------------------

    /// @inheritdoc IPriceProvider
    /// @dev price = usdPrice(tokenOut) / usdPrice(tokenIn), scaled to 18 decimals.
    function getPrice(
        address tokenIn,
        address tokenOut
    ) external view returns (uint256 price) {
        uint256 priceIn = _getUsdPrice(tokenIn);
        uint256 priceOut = _getUsdPrice(tokenOut);

        // Both priceOut and priceIn are in 18-decimal USD terms.
        // price(tokenOut/tokenIn) = priceOut / priceIn, expressed with 18 decimals.
        price = (priceOut * 1e18) / priceIn;
    }

    /// @inheritdoc IPriceProvider
    function getUsdPrice(
        address token
    ) external view returns (uint256 usdPrice) {
        return _getUsdPrice(token);
    }

    /// @inheritdoc IPriceProvider
    function isFeedRegistered(
        address token
    ) external view returns (bool registered) {
        return address(feeds[token].feed) > address(0);
    }

    // -------------------------------------------------------------------------
    // External — admin
    // -------------------------------------------------------------------------

    /// @notice Register or update a Chainlink USD feed for a token.
    /// @dev Reverts unless `feed` is flagged as an official Chainlink feed proxy.
    /// @param token              ERC-20 token address.
    /// @param feed               Chainlink AggregatorV3 feed address (token/USD).
    /// @param stalenessThreshold Maximum acceptable feed age in seconds.
    function registerFeed(
        address token,
        address feed,
        uint32 stalenessThreshold
    ) external onlyOwner {
        if (token == address(0) || feed == address(0)) revert ZeroAddress();
        if (stalenessThreshold == 0) revert ZeroStalenessThreshold();
        if (!FLAGS_REGISTRY.getFlag(feed)) revert UnofficialFeed(feed);
        feeds[token] = FeedConfig({ feed: IChainlinkFeed(feed), stalenessThreshold: stalenessThreshold });
        emit FeedRegistered(token, feed, stalenessThreshold);
    }

    /// @notice Remove a token feed.
    /// @param token ERC-20 token address.
    function removeFeed(
        address token
    ) external onlyOwner {
        delete feeds[token];
        emit FeedRemoved(token);
    }

    // -------------------------------------------------------------------------
    // Internal
    // -------------------------------------------------------------------------

    /// @dev Returns the USD price of one whole unit of `token`, normalised to 18 decimals.
    function _getUsdPrice(
        address token
    ) internal view returns (uint256) {
        FeedConfig storage config = feeds[token];
        if (address(config.feed) == address(0)) revert FeedNotRegistered(token);

        (, int256 answer,, uint256 updatedAt,) = config.feed.latestRoundData();

        if (block.timestamp - updatedAt > config.stalenessThreshold) {
            revert StalePrice(token, updatedAt, config.stalenessThreshold);
        }
        if (answer <= 0) revert InvalidPrice(token, answer);

        uint8 feedDecimals = config.feed.decimals();

        // answer > 0 is checked above, so casting int256 -> uint256 is safe.
        uint256 absAnswer;
        // forge-lint: disable-next-line(unsafe-typecast)
        absAnswer = uint256(answer);

        // Normalise to 18 decimals.
        if (feedDecimals < 18) {
            return absAnswer * 10 ** (18 - feedDecimals);
        } else if (feedDecimals > 18) {
            return absAnswer / 10 ** (feedDecimals - 18);
        }
        return absAnswer;
    }
}
