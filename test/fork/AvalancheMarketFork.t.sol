// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import { IMarket } from "../../src/interfaces/IMarket.sol";
import { AvalancheForkBase } from "./AvalancheForkBase.t.sol";

/// @title AvalancheMarketFork
/// @notice Fork tests for direct Market user flows: placeOrder, quote, swap (push-transfer),
///         cancelOrder, claimOrder, and price/registry sanity checks against live Avalanche state.
contract AvalancheMarketFork is AvalancheForkBase {
    using SafeERC20 for IERC20;
    // -------------------------------------------------------------------------
    // Discovery / registry
    // -------------------------------------------------------------------------

    function test_fork_market_discovery_factoryAndRouterResolveMarket() public view {
        assertEq(factory.getMarket(USDC_ADDR, WAVAX_ADDR), marketAddr);
        assertEq(orqRouter.getMarket(USDC_ADDR, WAVAX_ADDR), marketAddr);
        assertTrue(factory.isDeployedMarket(marketAddr));
        assertEq(factory.deployedMarketsLength(), 1);
    }

    // -------------------------------------------------------------------------
    // Live oracle
    // -------------------------------------------------------------------------

    function test_fork_market_priceProvider_getPrice_isSane() public view {
        uint256 price = priceProvider.getPrice(USDC_ADDR, WAVAX_ADDR);
        // Price is expressed as "cost of 1 whole WAVAX in USDC terms, 18-decimal".
        // Assert AVAX is between $1 and $10,000 to confirm the live feed is healthy.
        assertGt(price, 1e18);
        assertLt(price, 10_000e18);
    }

    // -------------------------------------------------------------------------
    // placeOrder
    // -------------------------------------------------------------------------

    function test_fork_market_placeOrder_depositsWavaxAndUpdatesQueue() public {
        uint256 makerWavaxBefore = IERC20(WAVAX_ADDR).balanceOf(maker);

        uint256 orderId = _placeOrder(10e18);

        assertEq(orderId, 1);
        assertEq(market.head(), 1);
        assertEq(market.tail(), 1);
        assertEq(makerWavaxBefore - IERC20(WAVAX_ADDR).balanceOf(maker), 10e18);
        assertEq(IERC20(WAVAX_ADDR).balanceOf(marketAddr), 10e18);

        (uint128 deposit,,,,, address orderOwner) = market.orders(orderId);
        assertEq(deposit, 10e18);
        assertEq(orderOwner, maker);
    }

    // -------------------------------------------------------------------------
    // quote
    // -------------------------------------------------------------------------

    function test_fork_market_quote_withLiquidity_returnsNonZero() public {
        _placeOrder(10e18);

        // USDC for 5 WAVAX at live oracle — fits inside 10 WAVAX order at any AVAX price.
        (uint256 amountOut, uint256 fee) = market.quote(_usdcForWavax(5e18));
        assertGt(amountOut, 0);
        assertEq(fee, 0); // market deployed with zero fee
    }

    function test_fork_market_quote_noLiquidity_returnsZero() public view {
        (uint256 amountOut, uint256 fee) = market.quote(100e6);
        assertEq(amountOut, 0);
        assertEq(fee, 0);
    }

    // -------------------------------------------------------------------------
    // swap — push-transfer pattern
    // -------------------------------------------------------------------------

    function test_fork_market_swap_singleOrder_fullFill() public {
        uint256 usdcIn = 1000e6;
        uint128 wavaxExpected = _wavaxForUsdc(usdcIn);
        _placeOrder(wavaxExpected);

        uint256 takerWavaxBefore = IERC20(WAVAX_ADDR).balanceOf(taker);

        uint256 wavaxOut = _directSwap(usdcIn);

        assertEq(wavaxOut, wavaxExpected);
        assertEq(IERC20(WAVAX_ADDR).balanceOf(taker) - takerWavaxBefore, wavaxExpected);
        // Queue is empty after full fill: quote returns 0.
        (uint256 qOut,) = market.quote(1e6);
        assertEq(qOut, 0);
    }

    function test_fork_market_swap_singleOrder_partialFill() public {
        _placeOrder(10e18); // 10 WAVAX order

        uint256 usdcIn = _usdcForWavax(5e18); // partial fill vs 10 WAVAX at any price
        // Pre-quote to know expected output, then assert swap matches.
        (uint256 quoted,) = market.quote(usdcIn);
        uint256 wavaxOut = _directSwap(usdcIn);

        assertEq(wavaxOut, quoted);
        assertGt(wavaxOut, 0);
        assertLt(wavaxOut, 10e18); // partial fill: less than the full order

        // Order is still active at head with the filled amount recorded.
        (, uint128 filled,,,,) = market.orders(1);
        assertEq(filled, wavaxOut);
    }

    function test_fork_market_swap_insufficientLiquidity_reverts() public {
        _placeOrder(1e18); // 1 WAVAX in market

        // Compute USDC needed for more than 1 WAVAX and add 1 USDC buffer.
        uint256 usdcFor2Wavax = _usdcForWavax(2e18) + 1e6;

        vm.startPrank(taker);
        IERC20(USDC_ADDR).safeTransfer(marketAddr, usdcFor2Wavax);
        vm.expectRevert(IMarket.InsufficientLiquidity.selector);
        market.swap(taker);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // cancelOrder
    // -------------------------------------------------------------------------

    function test_fork_market_cancelOrder_unfilled_refundsFullDeposit() public {
        _placeOrder(10e18);

        uint256 makerWavaxBefore = IERC20(WAVAX_ADDR).balanceOf(maker);

        vm.prank(maker);
        market.cancelOrder(1);

        assertEq(IERC20(WAVAX_ADDR).balanceOf(maker) - makerWavaxBefore, 10e18);
        // Queue empty: quote returns 0.
        (uint256 qOut,) = market.quote(1e6);
        assertEq(qOut, 0);
    }

    function test_fork_market_cancelOrder_partiallyFilled_refundsBothTokens() public {
        _placeOrder(10e18);

        // Partial fill: USDC for 5 WAVAX at live oracle (fits in 10 WAVAX order).
        _directSwap(_usdcForWavax(5e18));

        uint256 makerWavaxBefore = IERC20(WAVAX_ADDR).balanceOf(maker);
        uint256 makerUsdcBefore = IERC20(USDC_ADDR).balanceOf(maker);

        vm.prank(maker);
        market.cancelOrder(1);

        // Unfilled WAVAX portion refunded.
        assertGt(IERC20(WAVAX_ADDR).balanceOf(maker) - makerWavaxBefore, 0);
        // Accrued USDC transferred.
        assertGt(IERC20(USDC_ADDR).balanceOf(maker) - makerUsdcBefore, 0);
    }

    // -------------------------------------------------------------------------
    // claimOrder
    // -------------------------------------------------------------------------

    function test_fork_market_claimOrder_permissionless_transfersUsdcToMaker() public {
        uint256 usdcIn = 1000e6;
        uint128 wavaxAmount = _wavaxForUsdc(usdcIn);
        uint256 orderId = _placeOrder(wavaxAmount);

        _directSwap(usdcIn); // fully fills the order

        // Verify the order is fully filled before claiming.
        (uint128 deposit, uint128 filled,,,,) = market.orders(orderId);
        assertEq(filled, deposit);

        // A third party claims the order; USDC should go to the maker (permissionless).
        address stranger = makeAddr("stranger");
        uint256 makerUsdcBefore = IERC20(USDC_ADDR).balanceOf(maker);
        vm.prank(stranger);
        market.claimOrder(orderId);

        assertGt(IERC20(USDC_ADDR).balanceOf(maker) - makerUsdcBefore, 0);
    }
}
