// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import { Ownable2Step, Ownable } from "@openzeppelin/contracts/access/Ownable2Step.sol";

import { Market } from "./Market.sol";

/// @title MarketFactory
/// @notice Deploys and validates new Market contracts with standard parameter guards.
contract MarketFactory is Ownable2Step {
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

    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------

    event MarketDeployed(address indexed market, address indexed tokenOut, address indexed tokenIn);

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    error InvalidAddress();
    error FeeTooHigh(uint256 fee, uint256 maxFee);
    error MarketAlreadyExists(address tokenIn, address tokenOut);

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------

    constructor(
        address owner,
        address priceProvider_
    ) Ownable(owner) {
        if (priceProvider_ == address(0)) revert InvalidAddress();
        PRICE_PROVIDER = priceProvider_;
    }

    // -------------------------------------------------------------------------
    // External — read
    // -------------------------------------------------------------------------

    /// @notice Number of markets deployed by this factory.
    function deployedMarketsLength() external view returns (uint256) {
        return markets.length;
    }

    /// @notice Return the market address for a given token pair.
    /// @param tokenIn  Token swappers pay and makers claim.
    /// @param tokenOut Token makers deposit and swappers receive.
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

    /// @notice Deploy a new Market with validated parameters.
    /// @param tokenIn        Token swappers pay and makers claim.
    /// @param tokenOut       Token makers deposit and swappers receive.
    /// @param feeCollector   Address that receives swap fees.
    /// @param swapFee        Fee in FEE_DIVISOR units (100 = 1 BIP). Max MAX_SWAP_FEE.
    /// @param minOrderValue  Minimum order value in USD (18 decimals, 0 to disable).
    /// @param marketOwner    Owner of the deployed Market.
    /// @return market        Address of the deployed Market.
    function deployMarket(
        address tokenIn,
        address tokenOut,
        address feeCollector,
        uint256 swapFee,
        uint256 minOrderValue,
        address marketOwner
    ) external onlyOwner returns (address market) {
        if (tokenOut == address(0) || tokenIn == address(0)) revert InvalidAddress();
        if (feeCollector == address(0)) revert InvalidAddress();
        if (marketOwner == address(0)) revert InvalidAddress();
        if (swapFee > MAX_SWAP_FEE) revert FeeTooHigh(swapFee, MAX_SWAP_FEE);
        if (marketByPair[tokenIn][tokenOut] != address(0)) revert MarketAlreadyExists(tokenIn, tokenOut);

        market = address(
            new Market(
                Market.MarketSettings({
                    tokenOut: tokenOut,
                    tokenIn: tokenIn,
                    priceProvider: PRICE_PROVIDER,
                    feeCollector: feeCollector,
                    owner: marketOwner,
                    swapFee: swapFee,
                    minOrderValue: minOrderValue,
                    ordersEnabled: true,
                    swapEnabled: true
                })
            )
        );

        marketByPair[tokenIn][tokenOut] = market;
        markets.push(market);
        emit MarketDeployed(market, tokenOut, tokenIn);
    }
}
