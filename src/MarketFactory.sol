// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import { Ownable2Step, Ownable } from "@openzeppelin/contracts/access/Ownable2Step.sol";

import { IMarketFactory } from "./interfaces/IMarketFactory.sol";
import { IPriceProvider } from "./interfaces/IPriceProvider.sol";
import { Market } from "./Market.sol";

/// @title MarketFactory
/// @notice Deploys and administers Market contracts. The factory is the sole owner of every
///         market it deploys; all market configuration changes must flow through this contract.
///         A single global fee collector applies to swap fees across all markets.
contract MarketFactory is IMarketFactory, Ownable2Step {
    // -------------------------------------------------------------------------
    // Constants
    // -------------------------------------------------------------------------

    /// @notice Upper bound on swapFee: 50_000 = 5% (500 BIPs).
    uint256 public constant MAX_SWAP_FEE = 50_000;

    // -------------------------------------------------------------------------
    // Immutables
    // -------------------------------------------------------------------------

    /// @notice PriceProvider used when deploying markets. Fixed at construction.
    address public immutable PRICE_PROVIDER;

    // -------------------------------------------------------------------------
    // State
    // -------------------------------------------------------------------------

    /// @notice All markets deployed by this factory.
    address[] public markets;

    /// @notice Lookup: marketByPair[tokenIn][tokenOut] = deployed market address (address(0) if none).
    mapping(address tokenIn => mapping(address tokenOut => address market)) public marketByPair;

    /// @notice Returns true if the address is a market deployed by this factory.
    mapping(address market => bool) public isDeployedMarket;

    /// @inheritdoc IMarketFactory
    address public feeCollector;

    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------

    event MarketDeployed(address indexed market, address indexed tokenOut, address indexed tokenIn);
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
    // Constructor
    // -------------------------------------------------------------------------

    constructor(
        address owner,
        address priceProvider_,
        address feeCollector_
    ) Ownable(owner) {
        if (priceProvider_ == address(0)) revert InvalidAddress();
        if (feeCollector_ == address(0)) revert InvalidAddress();
        PRICE_PROVIDER = priceProvider_;
        feeCollector = feeCollector_;
    }

    // -------------------------------------------------------------------------
    // External — read
    // -------------------------------------------------------------------------

    /// @notice Number of markets deployed by this factory.
    function deployedMarketsLength() external view returns (uint256) {
        return markets.length;
    }

    /// @notice Return the market address for a given token pair.
    /// @param tokenIn  Token takers pay and makers claim.
    /// @param tokenOut Token makers deposit and takers receive.
    /// @return market  Deployed market address, or address(0) if none exists.
    function getMarket(
        address tokenIn,
        address tokenOut
    ) external view returns (address market) {
        return marketByPair[tokenIn][tokenOut];
    }

    // -------------------------------------------------------------------------
    // External — admin
    // -------------------------------------------------------------------------

    /// @notice Deploy a new Market owned by this factory.
    /// @param tokenIn        Token takers pay and makers claim.
    /// @param tokenOut       Token makers deposit and takers receive.
    /// @param swapFee        Fee in FEE_DIVISOR units (100 = 1 BIP). Max MAX_SWAP_FEE.
    /// @param minOrderValue  Minimum order value in USD (18 decimals, 0 to disable).
    /// @dev Reverts if either token has no feed configured in the configured price provider.
    /// @return market        Address of the deployed Market.
    function deployMarket(
        address tokenIn,
        address tokenOut,
        uint256 swapFee,
        uint256 minOrderValue
    ) external onlyOwner returns (address market) {
        if (tokenOut == address(0) || tokenIn == address(0)) revert InvalidAddress();
        if (swapFee > MAX_SWAP_FEE) revert FeeTooHigh(swapFee, MAX_SWAP_FEE);
        if (marketByPair[tokenIn][tokenOut] != address(0)) revert MarketAlreadyExists(tokenIn, tokenOut);
        _requireFeedRegistered(tokenIn);
        _requireFeedRegistered(tokenOut);

        market = address(
            new Market(
                Market.MarketSettings({
                    tokenOut: tokenOut,
                    tokenIn: tokenIn,
                    priceProvider: PRICE_PROVIDER,
                    factory: address(this),
                    swapFee: swapFee,
                    minOrderValue: minOrderValue,
                    ordersEnabled: true,
                    swapEnabled: true
                })
            )
        );

        isDeployedMarket[market] = true;
        marketByPair[tokenIn][tokenOut] = market;
        markets.push(market);
        emit MarketDeployed(market, tokenOut, tokenIn);
    }

    /// @notice Update the global fee collector address applied to all markets.
    /// @param newCollector New fee collector address.
    function updateFeeCollector(
        address newCollector
    ) external onlyOwner {
        if (newCollector == address(0)) revert InvalidAddress();
        if (newCollector == feeCollector) revert NoChange();
        emit FeeCollectorUpdated(feeCollector, newCollector);
        feeCollector = newCollector;
    }

    /// @notice Update the swap fee for a specific market.
    /// @param market  Address of the deployed market to update.
    /// @param newFee  New fee in FEE_DIVISOR units. Max Market.FEE_DIVISOR - 1.
    function setMarketSwapFee(
        address market,
        uint256 newFee
    ) external onlyOwner {
        if (!isDeployedMarket[market]) revert NotADeployedMarket(market);
        Market(market).updateSwapFee(newFee);
    }

    /// @notice Update the minimum order value for a specific market.
    /// @param market    Address of the deployed market to update.
    /// @param newValue  New minimum order value in USD (18 decimals). 0 disables the check.
    function setMarketMinOrderValue(
        address market,
        uint256 newValue
    ) external onlyOwner {
        if (!isDeployedMarket[market]) revert NotADeployedMarket(market);
        Market(market).updateMinOrderValue(newValue);
    }

    /// @notice Enable or disable order placement for a specific market.
    /// @param market   Address of the deployed market to update.
    /// @param enabled  True to allow orders, false to pause.
    function setMarketOrdersEnabled(
        address market,
        bool enabled
    ) external onlyOwner {
        if (!isDeployedMarket[market]) revert NotADeployedMarket(market);
        Market(market).updateOrdersEnabled(enabled);
    }

    /// @notice Enable or disable swapping for a specific market.
    /// @param market   Address of the deployed market to update.
    /// @param enabled  True to allow swaps, false to pause.
    function setMarketSwapEnabled(
        address market,
        bool enabled
    ) external onlyOwner {
        if (!isDeployedMarket[market]) revert NotADeployedMarket(market);
        Market(market).updateSwapEnabled(enabled);
    }

    // -------------------------------------------------------------------------
    // Internal
    // -------------------------------------------------------------------------

    /// @dev Ensures `token` has a configured feed in the configured price provider.
    function _requireFeedRegistered(
        address token
    ) internal view {
        if (!IPriceProvider(PRICE_PROVIDER).isFeedRegistered(token)) revert PriceFeedNotRegistered(token);
    }
}
