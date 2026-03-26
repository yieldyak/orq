// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { IOrqRouter } from "../../src/interfaces/IOrqRouter.sol";
import { AvalancheForkBase } from "./AvalancheForkBase.t.sol";

/// @title AvalancheRouterFork
/// @notice Fork tests for OrqRouter user flows: market discovery, quote/swap parity,
///         end-to-end settlement, fee payout, and slippage guard — against live Avalanche state.
contract AvalancheRouterFork is AvalancheForkBase {
    // -------------------------------------------------------------------------
    // Market discovery
    // -------------------------------------------------------------------------

    function test_fork_router_marketsLength_and_getAllMarkets() public view {
        assertEq(orqRouter.marketsLength(), 1);

        IOrqRouter.MarketInfo[] memory all = orqRouter.getAllMarkets();
        assertEq(all.length, 1);
        assertEq(all[0].market, marketAddr);
        assertEq(all[0].tokenOut, WAVAX_ADDR);
        assertEq(all[0].tokenIn, USDC_ADDR);
    }

    function test_fork_router_getMarket_resolvesDeployedMarket() public view {
        assertEq(orqRouter.getMarket(USDC_ADDR, WAVAX_ADDR), marketAddr);
        // Reverse direction has no market.
        assertEq(orqRouter.getMarket(WAVAX_ADDR, USDC_ADDR), address(0));
    }

    // -------------------------------------------------------------------------
    // Quote parity
    // -------------------------------------------------------------------------

    function test_fork_router_quote_matchesMarketQuote() public {
        _placeOrder(10e18);

        (uint256 routerOut, uint256 routerFee) = orqRouter.quote(USDC_ADDR, WAVAX_ADDR, 100e6);
        (uint256 marketOut, uint256 marketFee) = market.quote(100e6);

        assertEq(routerOut, marketOut);
        assertEq(routerFee, marketFee);
    }

    // -------------------------------------------------------------------------
    // Swap — end-to-end
    // -------------------------------------------------------------------------

    function test_fork_router_swap_endToEnd() public {
        _placeOrder(10e18);

        uint256 usdcIn = _usdcForWavax(5e18);
        (uint256 quotedOut,) = orqRouter.quote(USDC_ADDR, WAVAX_ADDR, usdcIn);

        uint256 takerWavaxBefore = IERC20(WAVAX_ADDR).balanceOf(taker);
        uint256 takerUsdcBefore = IERC20(USDC_ADDR).balanceOf(taker);

        uint256 wavaxOut = _routerSwap(usdcIn, quotedOut); // minAmountOut = exactly quoted

        assertEq(wavaxOut, quotedOut);
        assertEq(IERC20(WAVAX_ADDR).balanceOf(taker) - takerWavaxBefore, quotedOut);
        assertEq(takerUsdcBefore - IERC20(USDC_ADDR).balanceOf(taker), usdcIn);
    }

    // -------------------------------------------------------------------------
    // Slippage guard
    // -------------------------------------------------------------------------

    function test_fork_router_swap_minAmountOut_reverts() public {
        _placeOrder(10e18);

        uint256 usdcIn = _usdcForWavax(5e18);
        (uint256 quotedOut,) = orqRouter.quote(USDC_ADDR, WAVAX_ADDR, usdcIn);

        vm.startPrank(taker);
        IERC20(USDC_ADDR).approve(address(orqRouter), usdcIn);
        vm.expectRevert(abi.encodeWithSelector(IOrqRouter.InsufficientOutput.selector, quotedOut, quotedOut + 1));
        orqRouter.swap(USDC_ADDR, WAVAX_ADDR, usdcIn, quotedOut + 1, taker);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // Fee payout
    // -------------------------------------------------------------------------

    function test_fork_router_swap_fee_sentToFeeCollector() public {
        // Enable a 10 BIP fee (1_000 / 1_000_000 = 0.1%).
        vm.prank(owner);
        factory.setMarketSwapFee(marketAddr, 1000);

        _placeOrder(10e18);

        uint256 feeCollectorWavaxBefore = IERC20(WAVAX_ADDR).balanceOf(feeCollector);
        _routerSwap(_usdcForWavax(5e18), 0);

        assertGt(IERC20(WAVAX_ADDR).balanceOf(feeCollector) - feeCollectorWavaxBefore, 0);
    }

    // -------------------------------------------------------------------------
    // End-to-end: router swap then permissionless claimOrder
    // -------------------------------------------------------------------------

    function test_fork_router_swap_then_claimOrder_permissionless() public {
        uint256 usdcIn = 1000e6;
        uint128 wavaxAmount = _wavaxForUsdc(usdcIn);
        uint256 orderId = _placeOrder(wavaxAmount);

        // Router swap fully fills the order.
        _routerSwap(usdcIn, 0);

        // Verify the order is fully filled.
        (uint128 deposit, uint128 filled,,,,) = market.orders(orderId);
        assertEq(filled, deposit);

        // A third party claims the maker's USDC (permissionless).
        address stranger = makeAddr("stranger");
        uint256 makerUsdcBefore = IERC20(USDC_ADDR).balanceOf(maker);
        vm.prank(stranger);
        market.claimOrder(orderId);

        assertGt(IERC20(USDC_ADDR).balanceOf(maker) - makerUsdcBefore, 0);
    }
}
