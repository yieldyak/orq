// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { Ownable2Step, Ownable } from "@openzeppelin/contracts/access/Ownable2Step.sol";

import { IMarket } from "./interfaces/IMarket.sol";
import { IMarketFactory } from "./interfaces/IMarketFactory.sol";
import { IQBookRouter } from "./interfaces/IQBookRouter.sol";

/// @title QBookRouter
/// @notice Router for qBook markets. Market discovery is sourced from the immutable MarketFactory.
///         Takers interact with qBook rather than individual Market contracts.
contract QBookRouter is IQBookRouter, Ownable2Step {
    using SafeERC20 for IERC20;

    // -------------------------------------------------------------------------
    // Immutables
    // -------------------------------------------------------------------------

    /// @notice The MarketFactory used as the sole source of truth for market registry.
    address public immutable override FACTORY;

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------

    constructor(
        address owner,
        address factory
    ) Ownable(owner) {
        if (factory == address(0)) revert InvalidAddress();
        FACTORY = factory;
    }

    // -------------------------------------------------------------------------
    // External — read
    // -------------------------------------------------------------------------

    /// @notice Total number of markets deployed by the factory.
    function marketsLength() external view override returns (uint256) {
        return IMarketFactory(FACTORY).deployedMarketsLength();
    }

    /// @notice Returns info for all markets deployed by the factory.
    function getAllMarkets() external view override returns (MarketInfo[] memory info) {
        uint256 len = IMarketFactory(FACTORY).deployedMarketsLength();
        info = new MarketInfo[](len);
        for (uint256 i = 0; i < len; i++) {
            info[i] = _marketInfo(IMarketFactory(FACTORY).markets(i));
        }
    }

    /// @notice Resolve the market for a (tokenIn, tokenOut) pair.
    /// @param tokenIn  Token takers pay.
    /// @param tokenOut Token makers deposit / takers receive.
    /// @return         Market address, or address(0) if none exists.
    function getMarket(
        address tokenIn,
        address tokenOut
    ) external view override returns (address) {
        return IMarketFactory(FACTORY).marketByPair(tokenIn, tokenOut);
    }

    /// @notice Quote a swap of `amountIn` tokenIn for tokenOut.
    /// @param tokenIn   Token takers pay.
    /// @param tokenOut  Token makers deposit / takers receive.
    /// @param amountIn  Amount of tokenIn to swap.
    /// @return amountOut Expected tokenOut output (after fee).
    /// @return fee       Fee deducted in tokenOut units.
    function quote(
        address tokenIn,
        address tokenOut,
        uint256 amountIn
    ) external view override returns (uint256 amountOut, uint256 fee) {
        address market = IMarketFactory(FACTORY).marketByPair(tokenIn, tokenOut);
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
    ) external override returns (uint256 amountOut) {
        address market = IMarketFactory(FACTORY).marketByPair(tokenIn, tokenOut);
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
