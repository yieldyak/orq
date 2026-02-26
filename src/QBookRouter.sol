// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { Ownable2Step, Ownable } from "@openzeppelin/contracts/access/Ownable2Step.sol";

import { IMarket } from "./interfaces/IMarket.sol";
import { MarketFactory } from "./MarketFactory.sol";

/// @title QBookRouter
/// @notice Router for qBook markets. Market discovery is sourced from the immutable MarketFactory.
///         Swappers interact with qBook rather than individual Market contracts.
contract QBookRouter is Ownable2Step {
    using SafeERC20 for IERC20;

    // -------------------------------------------------------------------------
    // Types
    // -------------------------------------------------------------------------

    struct MarketInfo {
        /// @notice tokenOut for this market (what swappers receive / makers deposit).
        address tokenOut;
        /// @notice tokenIn for this market (what swappers pay / makers claim).
        address tokenIn;
        /// @notice Deployed Market contract address.
        address market;
    }

    // -------------------------------------------------------------------------
    // Immutables
    // -------------------------------------------------------------------------

    /// @notice The MarketFactory used as the sole source of truth for market registry.
    MarketFactory public immutable FACTORY;

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    error MarketNotFound(address tokenIn, address tokenOut);
    error InsufficientOutput(uint256 received, uint256 minAmountOut);
    error InvalidAddress();

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------

    constructor(
        address owner,
        address factory
    ) Ownable(owner) {
        if (factory == address(0)) revert InvalidAddress();
        FACTORY = MarketFactory(factory);
    }

    // -------------------------------------------------------------------------
    // External — read
    // -------------------------------------------------------------------------

    /// @notice Total number of markets deployed by the factory.
    function marketsLength() external view returns (uint256) {
        return FACTORY.deployedMarketsLength();
    }

    /// @notice Returns info for all markets deployed by the factory.
    function getAllMarkets() external view returns (MarketInfo[] memory info) {
        uint256 len = FACTORY.deployedMarketsLength();
        info = new MarketInfo[](len);
        for (uint256 i = 0; i < len; i++) {
            info[i] = _marketInfo(FACTORY.markets(i));
        }
    }

    /// @notice Resolve the market for a (tokenIn, tokenOut) pair.
    /// @param tokenIn  Token swappers pay.
    /// @param tokenOut Token makers deposit / swappers receive.
    /// @return         Market address, or address(0) if none exists.
    function getMarket(
        address tokenIn,
        address tokenOut
    ) external view returns (address) {
        return FACTORY.marketByPair(tokenIn, tokenOut);
    }

    /// @notice Quote a swap of `amountIn` tokenIn for tokenOut.
    /// @param tokenIn   Token swappers pay.
    /// @param tokenOut  Token makers deposit / swappers receive.
    /// @param amountIn  Amount of tokenIn to swap.
    /// @return amountOut Expected tokenOut output (after fee).
    /// @return fee       Fee deducted in tokenOut units.
    function quote(
        address tokenIn,
        address tokenOut,
        uint256 amountIn
    ) external view returns (uint256 amountOut, uint256 fee) {
        address market = FACTORY.marketByPair(tokenIn, tokenOut);
        if (market == address(0)) revert MarketNotFound(tokenIn, tokenOut);
        return IMarket(market).quote(amountIn);
    }

    // -------------------------------------------------------------------------
    // External — write
    // -------------------------------------------------------------------------

    /// @notice Swap `amountIn` of tokenIn for tokenOut.
    /// @dev    Pulls tokenIn from msg.sender, forwards to Market, reverts if output < minAmountOut.
    /// @param tokenIn      Token to pay.
    /// @param tokenOut     Token to receive.
    /// @param amountIn     Amount of tokenIn to pay.
    /// @param minAmountOut Minimum acceptable tokenOut output (slippage guard).
    /// @param receiver     Address to receive tokenOut.
    /// @return amountOut   Actual tokenOut received.
    function swap(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 minAmountOut,
        address receiver
    ) external returns (uint256 amountOut) {
        address market = FACTORY.marketByPair(tokenIn, tokenOut);
        if (market == address(0)) revert MarketNotFound(tokenIn, tokenOut);

        IERC20(tokenIn).safeTransferFrom(msg.sender, market, amountIn);
        amountOut = IMarket(market).swap(receiver);

        if (amountOut < minAmountOut) revert InsufficientOutput(amountOut, minAmountOut);
    }

    // -------------------------------------------------------------------------
    // Internal
    // -------------------------------------------------------------------------

    function _marketInfo(
        address market
    ) internal view returns (MarketInfo memory) {
        return MarketInfo({ tokenOut: IMarket(market).tokenOut(), tokenIn: IMarket(market).tokenIn(), market: market });
    }
}
