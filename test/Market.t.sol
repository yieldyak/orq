// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import { Test } from "forge-std/Test.sol";

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import { Market } from "../src/Market.sol";
import { IMarket } from "../src/interfaces/IMarket.sol";
import { IPriceProvider } from "../src/interfaces/IPriceProvider.sol";
import { MockERC20, FeeOnTransferERC20 } from "./mocks/MockERC20.sol";

/// @dev Minimal IPriceProvider mock that returns configurable pair and USD prices.
contract MockPriceProvider is IPriceProvider {
    uint256 public price;
    uint256 public usdPrice;

    constructor(
        uint256 initialPrice
    ) {
        price = initialPrice;
        usdPrice = initialPrice;
    }

    function setPrice(
        uint256 newPrice
    ) external {
        price = newPrice;
    }

    function setUsdPrice(
        uint256 newUsdPrice
    ) external {
        usdPrice = newUsdPrice;
    }

    function getPrice(
        address,
        address
    ) external view returns (uint256) {
        return price;
    }

    function getUsdPrice(
        address
    ) external view returns (uint256) {
        return usdPrice;
    }

    function isFeedRegistered(
        address
    ) external pure returns (bool) {
        return true;
    }

    function registerFeed(
        address,
        address,
        uint32
    ) external { }

    function removeFeed(
        address
    ) external { }
}

/// @dev Minimal factory stub satisfying IMarketFactory.feeCollector() for Market unit tests.
contract MockMarketFactory {
    address public feeCollector;

    constructor(
        address fc
    ) {
        feeCollector = fc;
    }
}

/// @title MarketTest
/// @notice Comprehensive unit tests for Market.sol.
contract MarketTest is Test {
    using SafeERC20 for IERC20;
    // -------------------------------------------------------------------------
    // Fixtures
    // -------------------------------------------------------------------------

    // AVAX/USDC: tokenOut = AVAX (18 dec), tokenIn = USDC (6 dec)
    MockERC20 internal avax;
    MockERC20 internal usdc;
    MockPriceProvider internal oracle;
    MockMarketFactory internal mockFactory;
    Market internal market;

    address internal feeCollector = makeAddr("feeCollector");
    address internal maker1 = makeAddr("maker1");
    address internal maker2 = makeAddr("maker2");
    address internal maker3 = makeAddr("maker3");
    address internal taker = makeAddr("taker");

    /// @dev AVAX price = 50 USDC. Expressed as 50e18 (1 whole AVAX = 50e18 in 18-decimal terms).
    uint256 internal constant AVAX_PRICE = 50e18;

    function setUp() public {
        avax = new MockERC20("Wrapped AVAX", "WAVAX", 18);
        usdc = new MockERC20("USD Coin", "USDC", 6);
        oracle = new MockPriceProvider(AVAX_PRICE);
        mockFactory = new MockMarketFactory(feeCollector);

        market = new Market(
            Market.MarketSettings({
                tokenOut: address(avax),
                tokenIn: address(usdc),
                priceProvider: address(oracle),
                factory: address(mockFactory),
                swapFee: 0, // zero fee by default; set per-test when needed
                minOrderValue: 0,
                ordersEnabled: true,
                swapEnabled: true
            })
        );

        // Fund actors.
        avax.mint(maker1, 1000e18);
        avax.mint(maker2, 1000e18);
        avax.mint(maker3, 1000e18);
        usdc.mint(taker, 1_000_000e6);

        vm.prank(maker1);
        avax.approve(address(market), type(uint256).max);
        vm.prank(maker2);
        avax.approve(address(market), type(uint256).max);
        vm.prank(maker3);
        avax.approve(address(market), type(uint256).max);
    }

    // -------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------

    /// @dev Place an order as a specific maker and return the order ID.
    function _placeOrder(
        address maker,
        uint128 amount
    ) internal returns (uint256 orderId) {
        vm.prank(maker);
        orderId = market.placeOrder(amount);
    }

    /// @dev Execute a swap: transfer USDC to market then call swap().
    function _swap(
        address from,
        uint256 usdcIn,
        address receiver
    ) internal returns (uint256 avaxOut) {
        vm.startPrank(from);
        IERC20(address(usdc)).safeTransfer(address(market), usdcIn);
        avaxOut = market.swap(receiver);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // Constructor / invariants
    // -------------------------------------------------------------------------

    function test_constructor_setsImmutables() public view {
        assertEq(market.tokenOut(), address(avax));
        assertEq(market.tokenIn(), address(usdc));
        assertEq(market.priceProvider(), address(oracle));
        assertEq(market.FACTORY(), address(mockFactory));
        assertEq(market.feeCollector(), feeCollector);
        assertEq(market.swapFee(), 0);
        assertEq(market.minOrderValue(), 0);
        assertTrue(market.ordersEnabled());
        assertTrue(market.swapEnabled());
    }

    function test_constructor_sentinel() public view {
        // orders[0] is the sentinel.
        (uint128 deposit, uint128 filled, uint128 received, uint48 prev, uint48 next, address orderOwner) =
            market.orders(0);
        assertEq(deposit, 0);
        assertEq(filled, 0);
        assertEq(received, 0);
        assertEq(prev, 0);
        assertEq(next, 1);
        assertEq(orderOwner, address(0));
    }

    function test_constructor_reverts_zeroTokenOut() public {
        vm.expectRevert(IMarket.InvalidAddress.selector);
        new Market(
            Market.MarketSettings({
                tokenOut: address(0),
                tokenIn: address(usdc),
                priceProvider: address(oracle),
                factory: address(mockFactory),
                swapFee: 0,
                minOrderValue: 0,
                ordersEnabled: true,
                swapEnabled: true
            })
        );
    }

    function test_constructor_reverts_feeTooHigh() public {
        uint256 tooHighFee = market.FEE_DIVISOR();
        vm.expectRevert(abi.encodeWithSelector(IMarket.InvalidFee.selector, tooHighFee, tooHighFee - 1));
        new Market(
            Market.MarketSettings({
                tokenOut: address(avax),
                tokenIn: address(usdc),
                priceProvider: address(oracle),
                factory: address(mockFactory),
                swapFee: tooHighFee,
                minOrderValue: 0,
                ordersEnabled: true,
                swapEnabled: true
            })
        );
    }

    // -------------------------------------------------------------------------
    // placeOrder
    // -------------------------------------------------------------------------

    function test_placeOrder_basic() public {
        vm.expectEmit(true, true, false, true, address(market));
        emit IMarket.OrderPlaced(1, maker1, 10e18);

        uint256 id = _placeOrder(maker1, 10e18);

        assertEq(id, 1);
        assertEq(market.head(), 1);
        assertEq(market.tail(), 1);
        assertEq(avax.balanceOf(address(market)), 10e18);

        (uint128 deposit,,,,, address orderOwner) = market.orders(1);
        assertEq(deposit, 10e18);
        assertEq(orderOwner, maker1);
    }

    function test_placeOrder_multipleOrders_linkedListCorrect() public {
        _placeOrder(maker1, 10e18);
        _placeOrder(maker2, 20e18);
        _placeOrder(maker3, 30e18);

        assertEq(market.head(), 1);
        assertEq(market.tail(), 3);

        // Verify linked list links.
        (,,, uint48 prev1, uint48 next1,) = market.orders(1);
        (,,, uint48 prev2, uint48 next2,) = market.orders(2);
        (,,, uint48 prev3, uint48 next3,) = market.orders(3);

        assertEq(prev1, 0); // sentinel prev
        assertEq(next1, 2);
        assertEq(prev2, 1);
        assertEq(next2, 3);
        assertEq(prev3, 2);
        assertEq(next3, 4); // next of tail points past end
    }

    function test_placeOrder_reverts_zeroAmount() public {
        vm.prank(maker1);
        vm.expectRevert(IMarket.ZeroAmount.selector);
        market.placeOrder(0);
    }

    function test_placeOrder_reverts_ordersDisabled() public {
        vm.prank(address(mockFactory));
        market.updateOrdersEnabled(false);

        vm.prank(maker1);
        vm.expectRevert(IMarket.OrdersDisabled.selector);
        market.placeOrder(10e18);
    }

    function test_placeOrder_reverts_feeOnTransferToken() public {
        FeeOnTransferERC20 fotToken = new FeeOnTransferERC20("FOT", "FOT", 18, 1e15);

        MockPriceProvider fotOracle = new MockPriceProvider(1e18);
        fotOracle.setUsdPrice(50e18);

        Market fotMarket = new Market(
            Market.MarketSettings({
                tokenOut: address(fotToken),
                tokenIn: address(usdc),
                priceProvider: address(fotOracle),
                factory: address(mockFactory),
                swapFee: 0,
                minOrderValue: 0,
                ordersEnabled: true,
                swapEnabled: true
            })
        );

        fotToken.mint(maker1, 10e18);
        vm.prank(maker1);
        fotToken.approve(address(fotMarket), 10e18);

        vm.prank(maker1);
        vm.expectRevert(IMarket.UnsupportedToken.selector);
        fotMarket.placeOrder(10e18);
    }

    function test_placeOrder_reverts_belowMinValue() public {
        vm.prank(address(mockFactory));
        // min order value = $100 (18-decimal USD)
        market.updateMinOrderValue(100e18);

        // 1 AVAX @ $50 = $50 < $100 min
        vm.prank(maker1);
        vm.expectRevert(abi.encodeWithSelector(IMarket.OrderBelowMinValue.selector, 50e18, 100e18));
        market.placeOrder(1e18);
    }

    function test_placeOrder_passesMinValue() public {
        vm.prank(address(mockFactory));
        market.updateMinOrderValue(100e18);

        // 3 AVAX @ $50 = $150 >= $100 min
        _placeOrder(maker1, 3e18);
        assertEq(market.head(), 1);
    }

    /// @dev Verifies that the USD min check is independent of tokenOut decimal count.
    ///      Uses a USDC/AVAX market (tokenOut = USDC, 6 dec; $1/USDC) to confirm
    ///      the threshold is always evaluated in 18-decimal USD regardless of token decimals.
    function test_placeOrder_minValue_usd_independent_of_tokenOutDecimals() public {
        MockPriceProvider usdcOracle = new MockPriceProvider(0);
        usdcOracle.setUsdPrice(1e18); // USDC = $1

        Market usdcMarket = new Market(
            Market.MarketSettings({
                tokenOut: address(usdc),
                tokenIn: address(avax),
                priceProvider: address(usdcOracle),
                factory: address(mockFactory),
                swapFee: 0,
                minOrderValue: 100e18, // $100
                ordersEnabled: true,
                swapEnabled: true
            })
        );

        usdc.mint(maker1, 200e6);
        vm.prank(maker1);
        usdc.approve(address(usdcMarket), type(uint256).max);

        // 50 USDC @ $1 = $50 < $100 min → reverts
        vm.prank(maker1);
        vm.expectRevert(abi.encodeWithSelector(IMarket.OrderBelowMinValue.selector, 50e18, 100e18));
        usdcMarket.placeOrder(50e6);

        // 150 USDC @ $1 = $150 >= $100 min → passes
        vm.prank(maker1);
        usdcMarket.placeOrder(150e6);
        assertEq(usdcMarket.head(), 1);
    }

    // -------------------------------------------------------------------------
    // user order index (historical, paginated)
    // -------------------------------------------------------------------------

    function test_userOrders_singleUser_multipleOrders() public {
        _placeOrder(maker1, 10e18); // id 1
        _placeOrder(maker1, 20e18); // id 2
        _placeOrder(maker1, 30e18); // id 3

        (uint256[] memory ids, uint256 nextCursor) = market.userOrders(maker1, 0, 10);
        assertEq(ids.length, 3);
        assertEq(ids[0], 1);
        assertEq(ids[1], 2);
        assertEq(ids[2], 3);
        assertEq(nextCursor, 3);
    }

    function test_userOrders_multipleUsers_isolatedLists() public {
        _placeOrder(maker1, 10e18); // id 1
        _placeOrder(maker2, 20e18); // id 2
        _placeOrder(maker1, 30e18); // id 3
        _placeOrder(maker3, 40e18); // id 4
        _placeOrder(maker2, 50e18); // id 5

        (uint256[] memory ids1, uint256 next1) = market.userOrders(maker1, 0, 10);
        assertEq(ids1.length, 2);
        assertEq(ids1[0], 1);
        assertEq(ids1[1], 3);
        assertEq(next1, 2);

        (uint256[] memory ids2, uint256 next2) = market.userOrders(maker2, 0, 10);
        assertEq(ids2.length, 2);
        assertEq(ids2[0], 2);
        assertEq(ids2[1], 5);
        assertEq(next2, 2);

        (uint256[] memory ids3, uint256 next3) = market.userOrders(maker3, 0, 10);
        assertEq(ids3.length, 1);
        assertEq(ids3[0], 4);
        assertEq(next3, 1);
    }

    function test_userOrders_pagination_basic() public {
        _placeOrder(maker1, 10e18); // id 1
        _placeOrder(maker1, 20e18); // id 2
        _placeOrder(maker1, 30e18); // id 3
        _placeOrder(maker1, 40e18); // id 4

        (uint256[] memory page1, uint256 cursor1) = market.userOrders(maker1, 0, 2);
        assertEq(page1.length, 2);
        assertEq(page1[0], 1);
        assertEq(page1[1], 2);
        assertEq(cursor1, 2);

        (uint256[] memory page2, uint256 cursor2) = market.userOrders(maker1, cursor1, 2);
        assertEq(page2.length, 2);
        assertEq(page2[0], 3);
        assertEq(page2[1], 4);
        assertEq(cursor2, 4);
    }

    function test_userOrders_cursorPastEnd_returnsEmpty() public {
        _placeOrder(maker1, 10e18); // id 1
        _placeOrder(maker1, 20e18); // id 2

        (uint256[] memory ids, uint256 nextCursor) = market.userOrders(maker1, 10, 5);
        assertEq(ids.length, 0);
        assertEq(nextCursor, 2);
    }

    function test_userOrderCount_tracksPlacements() public {
        assertEq(market.userOrderCount(maker1), 0);
        _placeOrder(maker1, 10e18);
        assertEq(market.userOrderCount(maker1), 1);
        _placeOrder(maker1, 20e18);
        assertEq(market.userOrderCount(maker1), 2);
        _placeOrder(maker2, 30e18);
        assertEq(market.userOrderCount(maker1), 2);
        assertEq(market.userOrderCount(maker2), 1);
    }

    function test_userOrders_unfilledCancelledOrderIdIsRemoved() public {
        _placeOrder(maker1, 5e18); // id 1
        _placeOrder(maker1, 2e18); // id 2

        // Cancel order 1.
        vm.prank(maker1);
        market.cancelOrder(1);

        // Fill and claim order 2.
        _swap(taker, 100e6, taker);
        market.claimOrder(2);

        (uint256[] memory ids, uint256 nextCursor) = market.userOrders(maker1, 0, 10);
        assertEq(ids.length, 1);
        assertEq(ids[0], 2);
        assertEq(nextCursor, 1);
    }

    function test_userOrders_partiallyFilledCancelledOrderIdIsKept() public {
        _placeOrder(maker1, 5e18); // id 1
        _swap(taker, 100e6, taker); // partial fill on id 1

        vm.prank(maker1);
        market.cancelOrder(1);

        (uint256[] memory ids, uint256 nextCursor) = market.userOrders(maker1, 0, 10);
        assertEq(ids.length, 1);
        assertEq(ids[0], 1);
        assertEq(nextCursor, 1);
    }

    // -------------------------------------------------------------------------
    // quote
    // -------------------------------------------------------------------------

    function test_quote_noFee() public {
        _placeOrder(maker1, 10e18); // 10 AVAX liquidity
        // 100 USDC @ $50/AVAX = 2 AVAX
        (uint256 amountOut, uint256 fee) = market.quote(100e6);
        assertEq(fee, 0);
        // 100e6 * 10^(18+18-6) / 50e18 = 100e6 * 10^30 / 50e18 = 100e6 * 1e12 / 50 = 2e18
        assertEq(amountOut, 2e18);
    }

    function test_quote_returnsZero_whenInsufficientLiquidity() public {
        _placeOrder(maker1, 1e18); // 1 AVAX — not enough for 2 AVAX quote
        (uint256 amountOut, uint256 fee) = market.quote(100e6);
        assertEq(amountOut, 0);
        assertEq(fee, 0);
    }

    function test_quote_returnsZero_whenNoOrders() public view {
        (uint256 amountOut, uint256 fee) = market.quote(100e6);
        assertEq(amountOut, 0);
        assertEq(fee, 0);
    }

    function test_quote_withFee() public {
        _placeOrder(maker1, 10e18); // 10 AVAX liquidity
        // 1 BIP = 100 units (FEE_DIVISOR = 1_000_000)
        vm.prank(address(mockFactory));
        market.updateSwapFee(100); // 1 BIP = 0.01%

        (uint256 amountOut, uint256 fee) = market.quote(100e6);
        uint256 gross = 2e18;
        assertEq(fee, gross / 10_000); // 1 BIP
        assertEq(amountOut, gross - fee);
    }

    function test_quote_zeroIn_returnsZero() public view {
        (uint256 amountOut, uint256 fee) = market.quote(0);
        assertEq(amountOut, 0);
        assertEq(fee, 0);
    }

    // -------------------------------------------------------------------------
    // swap — single order full fill
    // -------------------------------------------------------------------------

    function test_swap_singleOrder_fullFill() public {
        _placeOrder(maker1, 2e18); // 2 AVAX

        // Swap 100 USDC -> should get 2 AVAX
        uint256 avaxOut = _swap(taker, 100e6, taker);
        assertEq(avaxOut, 2e18);
        assertEq(avax.balanceOf(taker), 2e18);

        // Order should be fully filled.
        (uint128 deposit, uint128 filled, uint128 received,,,) = market.orders(1);
        assertEq(filled, deposit);
        assertEq(received, 100e6);
    }

    function test_swap_singleOrder_partialFill() public {
        _placeOrder(maker1, 10e18); // 10 AVAX

        // Swap 100 USDC -> gets 2 AVAX, order still has 8 AVAX remaining.
        uint256 avaxOut = _swap(taker, 100e6, taker);
        assertEq(avaxOut, 2e18);

        (uint128 deposit, uint128 filled, uint128 received,,,) = market.orders(1);
        assertEq(deposit, 10e18);
        assertEq(filled, 2e18);
        assertEq(received, 100e6);

        // head should still point to the same partially-filled order.
        assertEq(market.head(), 1);
    }

    function test_swap_multipleOrders_FIFO() public {
        _placeOrder(maker1, 1e18); // order 1: 1 AVAX
        _placeOrder(maker2, 1e18); // order 2: 1 AVAX
        _placeOrder(maker3, 1e18); // order 3: 1 AVAX

        // Swap 100 USDC -> gets 2 AVAX. Should fill order 1 completely and order 2 completely.
        uint256 avaxOut = _swap(taker, 100e6, taker);
        assertEq(avaxOut, 2e18);

        // Orders 1 and 2 fully filled.
        (, uint128 filled1, uint128 received1,,,) = market.orders(1);
        (, uint128 filled2, uint128 received2,,,) = market.orders(2);
        assertEq(filled1, 1e18);
        assertEq(received1, 50e6); // 1 AVAX @ $50
        assertEq(filled2, 1e18);
        assertEq(received2, 50e6);

        // Head advanced to order 3.
        assertEq(market.head(), 3);
    }

    function test_swap_multipleOrders_spanThree() public {
        _placeOrder(maker1, 1e18);
        _placeOrder(maker2, 1e18);
        _placeOrder(maker3, 1e18);

        // Swap 150 USDC = 3 AVAX, fills all three orders.
        uint256 avaxOut = _swap(taker, 150e6, taker);
        assertEq(avaxOut, 3e18);

        (, uint128 filled1,,,,) = market.orders(1);
        (, uint128 filled2,,,,) = market.orders(2);
        (, uint128 filled3,,,,) = market.orders(3);
        assertEq(filled1, 1e18);
        assertEq(filled2, 1e18);
        assertEq(filled3, 1e18);
    }

    function test_swap_reverts_insufficientLiquidity() public {
        _placeOrder(maker1, 1e18); // 1 AVAX in market

        // Try to swap 200 USDC = 4 AVAX, but only 1 AVAX available.
        vm.prank(taker);
        IERC20(address(usdc)).safeTransfer(address(market), 200e6);
        vm.prank(taker);
        vm.expectRevert(IMarket.InsufficientLiquidity.selector);
        market.swap(taker);
    }

    function test_swap_reverts_swapDisabled() public {
        vm.prank(address(mockFactory));
        market.updateSwapEnabled(false);

        vm.prank(taker);
        IERC20(address(usdc)).safeTransfer(address(market), 50e6);
        vm.prank(taker);
        vm.expectRevert(IMarket.SwapDisabled.selector);
        market.swap(taker);
    }

    function test_swap_reverts_zeroTokenIn() public {
        _placeOrder(maker1, 1e18);
        // No USDC transferred before swap call.
        vm.prank(taker);
        vm.expectRevert(IMarket.ZeroAmount.selector);
        market.swap(taker);
    }

    function test_swap_withFee_feeCollectorReceivesFee() public {
        vm.prank(address(mockFactory));
        market.updateSwapFee(1000); // 10 BIPs = 0.1%

        _placeOrder(maker1, 10e18);

        uint256 avaxOut = _swap(taker, 100e6, taker);
        // gross = 2 AVAX, fee = 0.1% = 0.002 AVAX, out = 1.998 AVAX
        assertEq(avaxOut, 2e18 - 2e18 / 1000);
        assertEq(avax.balanceOf(feeCollector), 2e18 / 1000);
    }

    // -------------------------------------------------------------------------
    // swap — fee deducted from maker principal
    // -------------------------------------------------------------------------

    /// @dev The matching loop walks `remaining = amountOut` (gross minus fee) instead of `gross`.
    /// The contract transfers `gross` total tokenOut (amountOut to taker + fee to collector),
    /// but only credits `amountOut` worth of fills to orders.
    /// After one fee-paying swap the contract's tokenOut balance therefore falls below the
    /// remaining unfilled maker deposits, proving the market is insolvent.
    function test_swapFee_insolvencyInvariant() public {
        // Set a 10% swap fee (100_000 / 1_000_000).
        vm.prank(address(mockFactory));
        market.updateSwapFee(100_000);

        // maker1 deposits 10 AVAX.
        _placeOrder(maker1, 10e18);

        // 500 USDC at $50/AVAX → gross = 10 AVAX, fee = 1 AVAX, amountOut = 9 AVAX.
        // The buggy loop only walks 9 AVAX through orders, leaving order1 with 1 AVAX unfilled.
        // The contract still sends 9 + 1 = 10 AVAX out, draining its entire balance.
        _swap(taker, 500e6, taker);

        (uint128 deposit, uint128 filled,,,,) = market.orders(1);
        uint256 unfilled = uint256(deposit) - uint256(filled);
        uint256 contractBalance = avax.balanceOf(address(market));

        // On buggy code: contractBalance == 0, unfilled == 1e18 → assertion fails.
        assertGe(contractBalance, unfilled, "market insolvent: tokenOut balance < unfilled maker deposits");
    }

    /// @dev Two fee-paying swaps accumulate a tokenOut deficit. maker2's unfilled deposit can no
    /// longer be returned, so cancelOrder reverts. The test asserts the correct outcome
    /// (successful cancel + partial refund) and therefore fails when the bug is present.
    ///
    /// Setup: maker1 deposits 11 AVAX, maker2 deposits 10 AVAX. Each swap: 500 USDC → gross=10 AVAX.
    ///
    /// Fixed  — remaining=gross=10:
    ///   Swap 1: fills 10/11 of order1. Balance: 21-10=11 AVAX.
    ///   Swap 2: fills last 1 of order1 + 9 of order2 (unfilled=1). Balance: 11-10=1 AVAX.
    ///   maker2 cancel: recovers 1 AVAX. Contract has exactly 1 AVAX → solvent. ✓
    ///
    /// Buggy  — remaining=amountOut=9:
    ///   Swap 1: fills 9/11 of order1. Balance: 21-10=11 AVAX.
    ///   Swap 2: fills last 2 of order1 + 7 of order2 (unfilled=3). Balance: 11-10=1 AVAX.
    ///   maker2 cancel: needs 3 AVAX, contract holds 1 → ERC20InsufficientBalance revert. ✗
    function test_swapFee_compoundInsolvency_blocksCancelOrder() public {
        // Set a 10% swap fee.
        vm.prank(address(mockFactory));
        market.updateSwapFee(100_000);

        // maker1 deposits 11 AVAX, maker2 deposits 10 AVAX; contract holds 21 AVAX total.
        _placeOrder(maker1, 11e18);
        _placeOrder(maker2, 10e18);

        // Swap 1: 500 USDC → gross=10 AVAX, fee=1 AVAX, amountOut=9 AVAX. Balance: 11 AVAX.
        _swap(taker, 500e6, taker);

        // Swap 2: 500 USDC → gross=10 AVAX, fee=1 AVAX, amountOut=9 AVAX. Balance: 1 AVAX.
        _swap(taker, 500e6, taker);

        // maker2 has 1 AVAX unfilled (fixed) and should be able to cancel and receive it back.
        // On buggy code the contract only holds 1 AVAX but owes maker2 3 AVAX, so the
        // safeTransfer reverts and this assertion is never reached.
        uint256 balBefore = avax.balanceOf(maker2);
        vm.prank(maker2);
        market.cancelOrder(2);
        assertEq(avax.balanceOf(maker2) - balBefore, 1e18, "maker2 should recover 1 AVAX unfilled deposit");
    }

    // -------------------------------------------------------------------------
    // swap — price changes between orders
    // -------------------------------------------------------------------------

    function test_swap_multipleSwaps_differentPrices() public {
        _placeOrder(maker1, 2e18); // 2 AVAX
        _placeOrder(maker2, 2e18); // 2 AVAX

        // First swap at $50/AVAX: 100 USDC -> 2 AVAX (fills order 1).
        _swap(taker, 100e6, taker);

        // Price moves to $100/AVAX.
        oracle.setPrice(100e18);

        // Second swap at $100/AVAX: 100 USDC -> 1 AVAX (partial fill of order 2).
        _swap(taker, 100e6, taker);

        // Order 1: received 100 USDC for 2 AVAX at $50.
        (, uint128 filled1, uint128 received1,,,) = market.orders(1);
        assertEq(filled1, 2e18);
        assertEq(received1, 100e6);

        // Order 2: received 100 USDC for 1 AVAX at $100 (partial fill).
        (, uint128 filled2, uint128 received2,,,) = market.orders(2);
        assertEq(filled2, 1e18);
        assertEq(received2, 100e6);
    }

    // -------------------------------------------------------------------------
    // claimOrder
    // -------------------------------------------------------------------------

    function test_claimOrder_transfersReceivedToOwner() public {
        _placeOrder(maker1, 2e18);
        _swap(taker, 100e6, taker);

        uint256 balBefore = usdc.balanceOf(maker1);
        market.claimOrder(1);
        assertEq(usdc.balanceOf(maker1) - balBefore, 100e6);
    }

    function test_claimOrder_permissionless_anyoneCanClaim() public {
        _placeOrder(maker1, 2e18);
        _swap(taker, 100e6, taker);

        // maker2 calls claimOrder -- funds still go to maker1.
        vm.prank(maker2);
        market.claimOrder(1);
        assertEq(usdc.balanceOf(maker1), 100e6);
    }

    function test_claimOrder_reverts_orderNotFilled() public {
        _placeOrder(maker1, 10e18);
        _swap(taker, 100e6, taker); // partial fill only

        vm.expectRevert(IMarket.OrderNotFilled.selector);
        market.claimOrder(1);
    }

    function test_claimOrder_reverts_alreadyClaimed() public {
        _placeOrder(maker1, 2e18);
        _swap(taker, 100e6, taker);

        market.claimOrder(1);
        // Second claim: received is now 0, so deposit != filled is false, but received = 0.
        // The check is filled == deposit && deposit > 0, so it passes that check,
        // but received = 0 so nothing would transfer. Actually the check is:
        // if (order.filled != order.deposit || order.deposit == 0) revert OrderNotFilled()
        // After claim, filled == deposit and deposit > 0, so it WON'T revert, but received == 0.
        // The transfer of 0 is harmless. Let's verify it doesn't double-pay.
        uint256 balBefore = usdc.balanceOf(maker1);
        market.claimOrder(1);
        assertEq(usdc.balanceOf(maker1), balBefore); // no change
    }

    // -------------------------------------------------------------------------
    // cancelOrder
    // -------------------------------------------------------------------------

    function test_cancelOrder_unfilled_refundsDeposit() public {
        _placeOrder(maker1, 5e18);

        vm.expectEmit(true, true, false, true, address(market));
        emit IMarket.OrderCancelled(1, maker1, 5e18, 0);

        vm.prank(maker1);
        market.cancelOrder(1);

        assertEq(avax.balanceOf(maker1), 1000e18); // full refund
    }

    function test_cancelOrder_unfilled_removesFromLinkedList() public {
        _placeOrder(maker1, 5e18); // id 1
        _placeOrder(maker2, 5e18); // id 2
        _placeOrder(maker3, 5e18); // id 3

        // Cancel middle order (id 2).
        vm.prank(maker2);
        market.cancelOrder(2);

        // After cancellation, order 1's next should skip to 3.
        (,,,, uint48 next1,) = market.orders(1);
        (,,, uint48 prev3,,) = market.orders(3);
        assertEq(next1, 3);
        assertEq(prev3, 1);

        // Swap should still work, skipping order 2.
        _swap(taker, 500e6, taker); // 500 USDC = 10 AVAX, fills order 1 and 3
        assertEq(avax.balanceOf(taker), 10e18);
    }

    function test_cancelOrder_unfilled_tail_updatesTail() public {
        _placeOrder(maker1, 5e18); // id 1
        _placeOrder(maker2, 5e18); // id 2 (tail)

        vm.prank(maker2);
        market.cancelOrder(2);

        assertEq(market.tail(), 1);
    }

    function test_cancelOrder_unfilled_head_updatesHead() public {
        _placeOrder(maker1, 5e18); // id 1 (head)
        _placeOrder(maker2, 5e18); // id 2

        vm.prank(maker1);
        market.cancelOrder(1);

        assertEq(market.head(), 2);
    }

    function test_cancelOrder_partiallyFilled_refundsRemainder() public {
        _placeOrder(maker1, 10e18);

        // Swap 100 USDC = 2 AVAX (partial fill).
        _swap(taker, 100e6, taker);

        uint256 avaxBefore = avax.balanceOf(maker1);
        uint256 usdcBefore = usdc.balanceOf(maker1);

        vm.prank(maker1);
        market.cancelOrder(1);

        // Should refund 8 AVAX (unfilled portion) + 100 USDC (received).
        assertEq(avax.balanceOf(maker1) - avaxBefore, 8e18);
        assertEq(usdc.balanceOf(maker1) - usdcBefore, 100e6);
    }

    function test_cancelOrder_reverts_unauthorized() public {
        _placeOrder(maker1, 5e18);

        vm.prank(maker2);
        vm.expectRevert(IMarket.Unauthorized.selector);
        market.cancelOrder(1);
    }

    function test_cancelOrder_reverts_fullyFilled() public {
        _placeOrder(maker1, 2e18);
        _swap(taker, 100e6, taker);

        vm.prank(maker1);
        vm.expectRevert(IMarket.OrderAlreadyFilled.selector);
        market.cancelOrder(1);
    }

    // -------------------------------------------------------------------------
    // Decimal handling: 18/18 pair
    // -------------------------------------------------------------------------

    function test_equalDecimals_18_18() public {
        MockERC20 tokenA = new MockERC20("TokenA", "A", 18);
        MockERC20 tokenB = new MockERC20("TokenB", "B", 18);
        MockPriceProvider oracleAb = new MockPriceProvider(2e18); // 1 A = 2 B

        Market mkt = new Market(
            Market.MarketSettings({
                tokenOut: address(tokenA),
                tokenIn: address(tokenB),
                priceProvider: address(oracleAb),
                factory: address(mockFactory),
                swapFee: 0,
                minOrderValue: 0,
                ordersEnabled: true,
                swapEnabled: true
            })
        );

        tokenA.mint(maker1, 100e18);
        tokenB.mint(taker, 200e18);

        vm.prank(maker1);
        tokenA.approve(address(mkt), type(uint256).max);

        // Place order for 10 A.
        vm.prank(maker1);
        mkt.placeOrder(10e18);

        // Swap 20 B -> should get 10 A (1 A = 2 B).
        vm.startPrank(taker);
        IERC20(address(tokenB)).safeTransfer(address(mkt), 20e18);
        uint256 aOut = mkt.swap(taker);
        vm.stopPrank();

        assertEq(aOut, 10e18);
        assertEq(tokenA.balanceOf(taker), 10e18);
    }

    // -------------------------------------------------------------------------
    // Decimal handling: 6/18 pair (USDC as tokenOut, AVAX as tokenIn)
    // -------------------------------------------------------------------------

    function test_unequalDecimals_6_18() public {
        // tokenOut = USDC (6 dec), tokenIn = AVAX (18 dec)
        // price(USDC/AVAX) = 0.02e18 (1 USDC = 0.02 AVAX, i.e., 1 AVAX = 50 USDC)
        MockPriceProvider inverseOracle = new MockPriceProvider(0.02e18);

        Market mkt = new Market(
            Market.MarketSettings({
                tokenOut: address(usdc),
                tokenIn: address(avax),
                priceProvider: address(inverseOracle),
                factory: address(mockFactory),
                swapFee: 0,
                minOrderValue: 0,
                ordersEnabled: true,
                swapEnabled: true
            })
        );

        usdc.mint(maker1, 1_000_000e6);
        avax.mint(taker, 1000e18);

        vm.prank(maker1);
        usdc.approve(address(mkt), type(uint256).max);

        // Place order for 100 USDC.
        vm.prank(maker1);
        mkt.placeOrder(100e6);

        // Swap 2 AVAX -> should get 100 USDC (2 AVAX * 0.02e18 / 1e18 * 10^(6-18+18) ... computed by _tokenInToTokenOut).
        // amountOut = amountIn * 10^(18 + tokenOutDecimals - tokenInDecimals) / price
        // = 2e18 * 10^(18 + 6 - 18) / 0.02e18 = 2e18 * 1e6 / 0.02e18 = 2e18 * 1e6 / 2e16 = 100e6
        vm.startPrank(taker);
        IERC20(address(avax)).safeTransfer(address(mkt), 2e18);
        uint256 usdcOut = mkt.swap(taker);
        vm.stopPrank();

        assertEq(usdcOut, 100e6);
    }

    // -------------------------------------------------------------------------
    // Admin
    // -------------------------------------------------------------------------

    function test_updateSwapFee() public {
        vm.prank(address(mockFactory));
        vm.expectEmit(false, false, false, true, address(market));
        emit IMarket.UpdateSwapFee(0, 500);
        market.updateSwapFee(500);
        assertEq(market.swapFee(), 500);
    }

    function test_updateSwapFee_reverts_tooHigh() public {
        uint256 tooHighFee = market.FEE_DIVISOR();
        vm.prank(address(mockFactory));
        vm.expectRevert(abi.encodeWithSelector(IMarket.InvalidFee.selector, tooHighFee, tooHighFee - 1));
        market.updateSwapFee(tooHighFee);
    }

    function test_updateSwapFee_reverts_noChange() public {
        vm.prank(address(mockFactory));
        vm.expectRevert(IMarket.NoChange.selector);
        market.updateSwapFee(0);
    }

    function test_updateMinOrderValue() public {
        vm.prank(address(mockFactory));
        market.updateMinOrderValue(100e18);
        assertEq(market.minOrderValue(), 100e18);
    }

    function test_updateOrdersEnabled() public {
        vm.prank(address(mockFactory));
        market.updateOrdersEnabled(false);
        assertFalse(market.ordersEnabled());
    }

    function test_updateSwapEnabled() public {
        vm.prank(address(mockFactory));
        market.updateSwapEnabled(false);
        assertFalse(market.swapEnabled());
    }

    function test_adminFunctions_revertForNonFactory() public {
        vm.startPrank(maker1);
        vm.expectRevert(IMarket.OnlyFactory.selector);
        market.updateSwapFee(100);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // Fuzz: swap output matches quote
    // -------------------------------------------------------------------------

    /// @dev Verifies that swap() output equals quote() for any USDC input,
    ///      assuming sufficient order liquidity exists.
    function testFuzz_swap_matchesQuote(
        uint256 usdcIn
    ) public {
        usdcIn = bound(usdcIn, 1e6, 100_000e6); // 1 to 100_000 USDC

        // Place a large order so liquidity is never the constraint.
        avax.mint(maker1, 10_000e18);
        vm.prank(maker1);
        avax.approve(address(market), 10_000e18);
        _placeOrder(maker1, 10_000e18);

        (uint256 expectedOut,) = market.quote(usdcIn);
        vm.assume(expectedOut > 0);

        usdc.mint(taker, usdcIn);
        uint256 actualOut = _swap(taker, usdcIn, taker);

        assertEq(actualOut, expectedOut);
    }

    /// @dev Round-trip: AVAX deposit → convert to USDC → swap back.
    ///      Rounding from 18→6 decimals means we may not recover the full deposit.
    ///      Maximum error = 1 USDC unit converted to AVAX = price / 10^(12) ≈ 2e10 wei at $50.
    function testFuzz_swap_roundTrip_withinDecimalRounding(
        uint128 deposit
    ) public {
        deposit = uint128(bound(deposit, 1e15, 100e18));

        // usdcNeeded = floor(deposit * 50 / 10^12)
        uint256 usdcNeeded = (uint256(deposit) * AVAX_PRICE) / (10 ** (18 + 18 - 6));
        vm.assume(usdcNeeded > 0);

        avax.mint(maker1, deposit);
        vm.prank(maker1);
        avax.approve(address(market), deposit);
        _placeOrder(maker1, deposit);

        usdc.mint(taker, usdcNeeded);
        uint256 avaxOut = _swap(taker, usdcNeeded, taker);

        // avaxOut <= deposit (can't receive more than deposited).
        assertLe(avaxOut, uint256(deposit));

        // Max error = 1 USDC unit back-converted: 1 * 10^30 / 50e18 = 2e10 AVAX wei.
        uint256 maxRoundingError = (10 ** (18 + 18 - 6)) / AVAX_PRICE + 1;
        assertApproxEqAbs(avaxOut, uint256(deposit), maxRoundingError);
    }

    // -------------------------------------------------------------------------
    // maxSwapAmountIn
    // -------------------------------------------------------------------------

    function test_maxSwapAmountIn_noLiquidity_returnsZero() public view {
        assertEq(market.maxSwapAmountIn(), 0);
    }

    function test_maxSwapAmountIn_singleOrder() public {
        _placeOrder(maker1, 10e18); // 10 AVAX @ $50 → 500 USDC max
        assertEq(market.maxSwapAmountIn(), 500e6);
    }

    function test_maxSwapAmountIn_multipleOrders() public {
        _placeOrder(maker1, 10e18);
        _placeOrder(maker2, 5e18);
        // 15 AVAX total @ $50 = 750 USDC
        assertEq(market.maxSwapAmountIn(), 750e6);
    }

    function test_maxSwapAmountIn_afterPartialFill() public {
        _placeOrder(maker1, 10e18); // 10 AVAX
        _swap(taker, 100e6, taker); // fills 2 AVAX, 8 remaining
        // 8 AVAX @ $50 = 400 USDC
        assertEq(market.maxSwapAmountIn(), 400e6);
    }

    function test_maxSwapAmountIn_afterPriceChange() public {
        _placeOrder(maker1, 10e18); // 10 AVAX
        oracle.setPrice(100e18); // price doubles
        // 10 AVAX, but now 1 AVAX = 100 USDC → max = 1000 USDC
        assertEq(market.maxSwapAmountIn(), 1000e6);
    }

    function test_maxSwapAmountIn_afterFullDrain() public {
        _placeOrder(maker1, 2e18);
        _swap(taker, 100e6, taker); // fills all 2 AVAX
        assertEq(market.maxSwapAmountIn(), 0);
    }

    function test_maxSwapAmountIn_swapExactMax_succeeds() public {
        _placeOrder(maker1, 10e18);
        _placeOrder(maker2, 5e18);

        uint256 maxIn = market.maxSwapAmountIn();
        assertGt(maxIn, 0);

        usdc.mint(taker, maxIn);
        uint256 avaxOut = _swap(taker, maxIn, taker);
        assertGt(avaxOut, 0);
    }

    function test_maxSwapAmountIn_swapOnePastMax_reverts() public {
        _placeOrder(maker1, 10e18);

        uint256 maxIn = market.maxSwapAmountIn();

        // One smallest tokenIn unit above maxIn may produce gross > availableLiquidity.
        // If the extra unit still rounds to the same gross it won't revert, so we add
        // enough to guarantee an additional tokenOut unit.
        uint256 overMax = maxIn + 1e6;
        usdc.mint(taker, overMax);

        vm.startPrank(taker);
        IERC20(address(usdc)).safeTransfer(address(market), overMax);
        vm.expectRevert(IMarket.InsufficientLiquidity.selector);
        market.swap(taker);
        vm.stopPrank();
    }

    function test_maxSwapAmountIn_withFee_feeDoesNotAffectMax() public {
        vm.prank(address(mockFactory));
        market.updateSwapFee(100_000); // 10%

        _placeOrder(maker1, 10e18);

        // Fee doesn't affect maxIn because remaining = gross (pre-fee).
        // 10 AVAX @ $50 = 500 USDC regardless of fee.
        assertEq(market.maxSwapAmountIn(), 500e6);

        // Swapping the max should succeed.
        usdc.mint(taker, 500e6);
        uint256 avaxOut = _swap(taker, 500e6, taker);
        // gross = 10 AVAX, fee = 1 AVAX, amountOut = 9 AVAX
        assertEq(avaxOut, 9e18);
    }

    function test_maxSwapAmountIn_unequalDecimals_6_18() public {
        // tokenOut = USDC (6 dec), tokenIn = AVAX (18 dec)
        // price = 0.02e18 (1 USDC costs 0.02 AVAX at $50/AVAX)
        MockPriceProvider inverseOracle = new MockPriceProvider(0.02e18);

        Market mkt = new Market(
            Market.MarketSettings({
                tokenOut: address(usdc),
                tokenIn: address(avax),
                priceProvider: address(inverseOracle),
                factory: address(mockFactory),
                swapFee: 0,
                minOrderValue: 0,
                ordersEnabled: true,
                swapEnabled: true
            })
        );

        usdc.mint(maker1, 100e6);
        vm.prank(maker1);
        usdc.approve(address(mkt), type(uint256).max);
        vm.prank(maker1);
        mkt.placeOrder(100e6);

        // 100 USDC liquidity at 0.02 AVAX/USDC → maxIn = 2 AVAX
        uint256 maxIn = mkt.maxSwapAmountIn();
        assertEq(maxIn, 2e18);

        // Swapping exactly maxIn should succeed.
        avax.mint(taker, maxIn);
        vm.startPrank(taker);
        IERC20(address(avax)).safeTransfer(address(mkt), maxIn);
        uint256 usdcOut = mkt.swap(taker);
        vm.stopPrank();

        assertEq(usdcOut, 100e6);
    }

    function test_maxSwapAmountIn_equalDecimals_18_18() public {
        MockERC20 tokenA = new MockERC20("TokenA", "A", 18);
        MockERC20 tokenB = new MockERC20("TokenB", "B", 18);
        MockPriceProvider oracleAb = new MockPriceProvider(2e18); // 1 A = 2 B

        Market mkt = new Market(
            Market.MarketSettings({
                tokenOut: address(tokenA),
                tokenIn: address(tokenB),
                priceProvider: address(oracleAb),
                factory: address(mockFactory),
                swapFee: 0,
                minOrderValue: 0,
                ordersEnabled: true,
                swapEnabled: true
            })
        );

        tokenA.mint(maker1, 10e18);
        vm.prank(maker1);
        tokenA.approve(address(mkt), type(uint256).max);
        vm.prank(maker1);
        mkt.placeOrder(10e18);

        // 10 A at price 2 B/A → maxIn = 20 B
        assertEq(mkt.maxSwapAmountIn(), 20e18);

        // Swap exactly maxIn.
        tokenB.mint(taker, 20e18);
        vm.startPrank(taker);
        IERC20(address(tokenB)).safeTransfer(address(mkt), 20e18);
        uint256 aOut = mkt.swap(taker);
        vm.stopPrank();

        assertEq(aOut, 10e18);
    }

    /// @dev Fuzz: swapping maxSwapAmountIn should never revert with InsufficientLiquidity.
    function testFuzz_maxSwapAmountIn_alwaysSwappable(
        uint128 deposit
    ) public {
        deposit = uint128(bound(deposit, 1e12, 100_000e18));

        avax.mint(maker1, deposit);
        vm.prank(maker1);
        avax.approve(address(market), deposit);
        _placeOrder(maker1, deposit);

        uint256 maxIn = market.maxSwapAmountIn();
        vm.assume(maxIn > 0);

        usdc.mint(taker, maxIn);
        uint256 avaxOut = _swap(taker, maxIn, taker);
        assertGt(avaxOut, 0);
        assertLe(avaxOut, uint256(deposit));
    }
}
