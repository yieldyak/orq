// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import { Test } from "forge-std/Test.sol";

import { QBookRouter } from "../src/QBookRouter.sol";
import { MarketFactory } from "../src/MarketFactory.sol";
import { Market } from "../src/Market.sol";
import { ChainlinkPriceProvider } from "../src/ChainlinkPriceProvider.sol";
import { IQBookRouter } from "../src/interfaces/IQBookRouter.sol";
import { IMarketFactory } from "../src/interfaces/IMarketFactory.sol";
import { IPriceProvider } from "../src/interfaces/IPriceProvider.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";
import { MockChainlinkFeed } from "./mocks/MockChainlinkFeed.sol";
import { MockChainlinkFlags } from "./mocks/MockChainlinkFlags.sol";

/// @title QBookRouterTest
/// @notice Integration tests for QBookRouter router and MarketFactory.
contract QBookRouterTest is Test {
    // -------------------------------------------------------------------------
    // Actors / contracts
    // -------------------------------------------------------------------------

    address internal owner = makeAddr("owner");
    address internal feeCollector = makeAddr("feeCollector");
    address internal maker = makeAddr("maker");
    address internal taker = makeAddr("taker");
    address internal stranger = makeAddr("stranger");

    MockERC20 internal avax;
    MockERC20 internal usdc;
    MockERC20 internal btc;

    MockChainlinkFeed internal avaxUsdFeed;
    MockChainlinkFeed internal usdcUsdFeed;
    MockChainlinkFeed internal btcUsdFeed;
    MockChainlinkFlags internal flagsRegistry;

    ChainlinkPriceProvider internal priceProvider;
    MarketFactory internal factory;
    QBookRouter internal qBook;

    // -------------------------------------------------------------------------
    // setUp
    // -------------------------------------------------------------------------

    function setUp() public {
        avax = new MockERC20("Wrapped AVAX", "WAVAX", 18);
        usdc = new MockERC20("USD Coin", "USDC", 6);
        btc = new MockERC20("Wrapped BTC", "WBTC", 8);

        // Chainlink feeds: 8-decimal, price in USD.
        avaxUsdFeed = new MockChainlinkFeed(8, 50e8); // $50
        usdcUsdFeed = new MockChainlinkFeed(8, 1e8); // $1
        btcUsdFeed = new MockChainlinkFeed(8, 100_000e8); // $100,000

        flagsRegistry = new MockChainlinkFlags();
        flagsRegistry.setFlag(address(avaxUsdFeed), true);
        flagsRegistry.setFlag(address(usdcUsdFeed), true);
        flagsRegistry.setFlag(address(btcUsdFeed), true);

        priceProvider = new ChainlinkPriceProvider(owner, address(flagsRegistry));

        vm.startPrank(owner);
        priceProvider.registerFeed(address(avax), address(avaxUsdFeed), 3600);
        priceProvider.registerFeed(address(usdc), address(usdcUsdFeed), 3600);
        priceProvider.registerFeed(address(btc), address(btcUsdFeed), 3600);
        vm.stopPrank();

        factory = new MarketFactory(owner, address(priceProvider), feeCollector);
        qBook = new QBookRouter(owner, address(factory));

        // Fund actors.
        avax.mint(maker, 1000e18);
        usdc.mint(taker, 10_000_000e6);
        btc.mint(maker, 100e8);
    }

    // -------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------

    function _deployMarket(
        address tokenOut,
        address tokenIn,
        uint256 fee
    ) internal returns (address market) {
        vm.prank(owner);
        market = factory.deployMarket(tokenIn, tokenOut, fee, 0);
    }

    function _placeMakerOrder(
        address tokenOut,
        address marketAddr,
        address makerAddr,
        uint128 amount
    ) internal {
        vm.startPrank(makerAddr);
        MockERC20(tokenOut).approve(marketAddr, amount);
        Market(marketAddr).placeOrder(amount);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // ChainlinkPriceProvider
    // -------------------------------------------------------------------------

    function test_priceProvider_avaxUsdc() public view {
        // price(AVAX/USDC) = avaxUsd / usdcUsd = $50/$1 = 50e18
        uint256 price = priceProvider.getPrice(address(usdc), address(avax));
        assertEq(price, 50e18);
    }

    function test_priceProvider_usdcAvax() public view {
        // price(USDC/AVAX) = usdcUsd / avaxUsd = $1/$50 = 0.02e18
        uint256 price = priceProvider.getPrice(address(avax), address(usdc));
        assertEq(price, 0.02e18);
    }

    function test_priceProvider_crossRate_avaxBtc() public view {
        // price(AVAX/WBTC) = avaxUsd / btcUsd = $50/$100000 = 0.0005e18 = 5e14
        uint256 price = priceProvider.getPrice(address(btc), address(avax));
        assertEq(price, 5e14);
    }

    function test_priceProvider_stalePrice_reverts() public {
        // Advance time past staleness threshold.
        vm.warp(block.timestamp + 3601);
        vm.expectRevert(
            abi.encodeWithSelector(
                IPriceProvider.StalePrice.selector, address(usdc), usdcUsdFeed.updatedAt(), uint32(3600)
            )
        );
        priceProvider.getPrice(address(usdc), address(avax));
    }

    function test_priceProvider_negativePrice_reverts() public {
        avaxUsdFeed.setAnswer(-1);
        vm.expectRevert(abi.encodeWithSelector(IPriceProvider.InvalidPrice.selector, address(avax), int256(-1)));
        priceProvider.getPrice(address(usdc), address(avax));
    }

    function test_priceProvider_unregisteredToken_reverts() public {
        address unknown = makeAddr("unknown");
        vm.expectRevert(abi.encodeWithSelector(IPriceProvider.FeedNotRegistered.selector, unknown));
        priceProvider.getPrice(address(usdc), unknown);
    }

    function test_priceProvider_registerFeed_onlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert();
        priceProvider.registerFeed(address(avax), address(avaxUsdFeed), 3600);
    }

    function test_priceProvider_constructor_reverts_zeroFlagsRegistry() public {
        vm.expectRevert(abi.encodeWithSelector(IPriceProvider.ZeroAddress.selector));
        new ChainlinkPriceProvider(owner, address(0));
    }

    function test_priceProvider_registerFeed_reverts_unofficialFeed() public {
        MockChainlinkFeed unofficialFeed = new MockChainlinkFeed(8, 2e8);
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(IPriceProvider.UnofficialFeed.selector, address(unofficialFeed)));
        priceProvider.registerFeed(address(avax), address(unofficialFeed), 3600);
    }

    function test_priceProvider_removeFeed() public {
        vm.prank(owner);
        priceProvider.removeFeed(address(avax));

        vm.expectRevert(abi.encodeWithSelector(IPriceProvider.FeedNotRegistered.selector, address(avax)));
        priceProvider.getPrice(address(usdc), address(avax));
    }

    // -------------------------------------------------------------------------
    // MarketFactory — deployment
    // -------------------------------------------------------------------------

    function test_factory_deployMarket_basicProperties() public {
        address marketAddr = _deployMarket(address(avax), address(usdc), 0);

        Market m = Market(marketAddr);
        assertEq(m.tokenOut(), address(avax));
        assertEq(m.tokenIn(), address(usdc));
        assertEq(m.priceProvider(), address(priceProvider));
        assertEq(m.feeCollector(), feeCollector);
        assertEq(m.FACTORY(), address(factory));
        assertTrue(m.ordersEnabled());
        assertTrue(m.swapEnabled());
    }

    function test_factory_deployMarket_marketOwnedByFactory() public {
        address marketAddr = _deployMarket(address(avax), address(usdc), 0);
        assertEq(Market(marketAddr).FACTORY(), address(factory));
        assertTrue(factory.isDeployedMarket(marketAddr));
    }

    function test_factory_deployMarket_emitsEvent() public {
        vm.prank(owner);
        vm.expectEmit(false, true, true, false);
        emit IMarketFactory.MarketDeployed(address(0), address(avax), address(usdc));
        factory.deployMarket(address(usdc), address(avax), 0, 0);
    }

    function test_factory_deployMarket_reverts_feeTooHigh() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.FeeTooHigh.selector, 50_001, 50_000));
        factory.deployMarket(address(usdc), address(avax), 50_001, 0);
    }

    function test_factory_deployMarket_reverts_onlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert();
        factory.deployMarket(address(usdc), address(avax), 0, 0);
    }

    function test_factory_deployMarket_reverts_missingPriceFeed() public {
        address noFeedToken = address(new MockERC20("No Feed Token", "NOF", 18));
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.PriceFeedNotRegistered.selector, noFeedToken));
        factory.deployMarket(address(usdc), noFeedToken, 0, 0);
    }

    function test_factory_deployedMarketsLength() public {
        assertEq(factory.deployedMarketsLength(), 0);
        _deployMarket(address(avax), address(usdc), 0);
        assertEq(factory.deployedMarketsLength(), 1);
    }

    function test_factory_getMarket_returnsDeployedMarket() public {
        address marketAddr = _deployMarket(address(avax), address(usdc), 0);
        assertEq(factory.getMarket(address(usdc), address(avax)), marketAddr);
    }

    function test_factory_getMarket_returnsZeroForUnknownPair() public view {
        assertEq(factory.getMarket(address(usdc), address(avax)), address(0));
    }

    function test_factory_deployMarket_reverts_duplicatePair() public {
        vm.prank(owner);
        factory.deployMarket(address(usdc), address(avax), 0, 0);

        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(IMarketFactory.MarketAlreadyExists.selector, address(usdc), address(avax))
        );
        factory.deployMarket(address(usdc), address(avax), 0, 0);
    }

    /// @dev Price provider is immutable — the public accessor reflects constructor value.
    function test_factory_priceProvider_isImmutable() public view {
        assertEq(factory.PRICE_PROVIDER(), address(priceProvider));
    }

    // -------------------------------------------------------------------------
    // MarketFactory — global fee collector
    // -------------------------------------------------------------------------

    function test_factory_feeCollector_setOnConstruction() public view {
        assertEq(factory.feeCollector(), feeCollector);
    }

    function test_factory_updateFeeCollector() public {
        address newCollector = makeAddr("newCollector");
        vm.prank(owner);
        vm.expectEmit(false, false, false, true);
        emit IMarketFactory.FeeCollectorUpdated(feeCollector, newCollector);
        factory.updateFeeCollector(newCollector);
        assertEq(factory.feeCollector(), newCollector);
    }

    function test_factory_updateFeeCollector_reverts_zeroAddress() public {
        vm.prank(owner);
        vm.expectRevert(IMarketFactory.InvalidAddress.selector);
        factory.updateFeeCollector(address(0));
    }

    function test_factory_updateFeeCollector_reverts_noChange() public {
        vm.prank(owner);
        vm.expectRevert(IMarketFactory.NoChange.selector);
        factory.updateFeeCollector(feeCollector);
    }

    function test_factory_updateFeeCollector_reverts_onlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert();
        factory.updateFeeCollector(makeAddr("newCollector"));
    }

    /// @dev Market reads fee collector from factory dynamically: updating factory reflects in market.
    function test_market_feeCollector_followsFactory() public {
        address marketAddr = _deployMarket(address(avax), address(usdc), 0);
        assertEq(Market(marketAddr).feeCollector(), feeCollector);

        address newCollector = makeAddr("newCollector");
        vm.prank(owner);
        factory.updateFeeCollector(newCollector);

        assertEq(Market(marketAddr).feeCollector(), newCollector);
    }

    /// @dev Swap fee payout goes to the current factory fee collector, not a stale cached value.
    function test_swap_feeCollector_updatedMidStream() public {
        address marketAddr = _deployMarket(address(avax), address(usdc), 1000); // 10 BIPs

        _placeMakerOrder(address(avax), marketAddr, maker, 10e18);

        // First swap: fee goes to original feeCollector.
        vm.startPrank(taker);
        usdc.approve(address(qBook), type(uint256).max);
        qBook.swap(address(usdc), address(avax), 100e6, 0, taker);
        vm.stopPrank();

        uint256 feeAfterFirst = avax.balanceOf(feeCollector);
        assertGt(feeAfterFirst, 0);

        // Update fee collector to a new address.
        address newCollector = makeAddr("newCollector");
        vm.prank(owner);
        factory.updateFeeCollector(newCollector);

        // Place and swap again.
        avax.mint(maker, 10e18);
        _placeMakerOrder(address(avax), marketAddr, maker, 10e18);

        vm.startPrank(taker);
        qBook.swap(address(usdc), address(avax), 100e6, 0, taker);
        vm.stopPrank();

        // New fee collector received the fee for the second swap; original unchanged.
        assertGt(avax.balanceOf(newCollector), 0);
        assertEq(avax.balanceOf(feeCollector), feeAfterFirst);
    }

    // -------------------------------------------------------------------------
    // MarketFactory — per-market admin forwarders
    // -------------------------------------------------------------------------

    function test_factory_setMarketSwapFee() public {
        address marketAddr = _deployMarket(address(avax), address(usdc), 0);

        vm.prank(owner);
        factory.setMarketSwapFee(marketAddr, 500);
        assertEq(Market(marketAddr).swapFee(), 500);
    }

    function test_factory_setMarketSwapFee_reverts_notDeployedMarket() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.NotADeployedMarket.selector, address(0xdead)));
        factory.setMarketSwapFee(address(0xdead), 500);
    }

    function test_factory_setMarketSwapFee_reverts_onlyOwner() public {
        address marketAddr = _deployMarket(address(avax), address(usdc), 0);
        vm.prank(stranger);
        vm.expectRevert();
        factory.setMarketSwapFee(marketAddr, 500);
    }

    function test_factory_setMarketMinOrderValue() public {
        address marketAddr = _deployMarket(address(avax), address(usdc), 0);

        vm.prank(owner);
        factory.setMarketMinOrderValue(marketAddr, 100e18);
        assertEq(Market(marketAddr).minOrderValue(), 100e18);
    }

    function test_factory_setMarketMinOrderValue_reverts_notDeployedMarket() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.NotADeployedMarket.selector, address(0xdead)));
        factory.setMarketMinOrderValue(address(0xdead), 100e18);
    }

    function test_factory_setMarketOrdersEnabled() public {
        address marketAddr = _deployMarket(address(avax), address(usdc), 0);

        vm.prank(owner);
        factory.setMarketOrdersEnabled(marketAddr, false);
        assertFalse(Market(marketAddr).ordersEnabled());
    }

    function test_factory_setMarketOrdersEnabled_reverts_notDeployedMarket() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.NotADeployedMarket.selector, address(0xdead)));
        factory.setMarketOrdersEnabled(address(0xdead), false);
    }

    function test_factory_setMarketSwapEnabled() public {
        address marketAddr = _deployMarket(address(avax), address(usdc), 0);

        vm.prank(owner);
        factory.setMarketSwapEnabled(marketAddr, false);
        assertFalse(Market(marketAddr).swapEnabled());
    }

    function test_factory_setMarketSwapEnabled_reverts_notDeployedMarket() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.NotADeployedMarket.selector, address(0xdead)));
        factory.setMarketSwapEnabled(address(0xdead), false);
    }

    function test_factory_adminForwarders_revertForNonOwner() public {
        address marketAddr = _deployMarket(address(avax), address(usdc), 0);

        vm.startPrank(stranger);
        vm.expectRevert();
        factory.setMarketSwapFee(marketAddr, 500);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // QBookRouter — factory wiring
    // -------------------------------------------------------------------------

    function test_qBookRouter_factory_isImmutable() public view {
        assertEq(address(qBook.FACTORY()), address(factory));
    }

    function test_qBookRouter_constructor_reverts_zeroFactory() public {
        vm.expectRevert(abi.encodeWithSelector(IQBookRouter.InvalidAddress.selector));
        new QBookRouter(owner, address(0));
    }

    // -------------------------------------------------------------------------
    // QBookRouter — registry backed by factory
    // -------------------------------------------------------------------------

    function test_queueBook_marketsLength_reflectsFactory() public {
        assertEq(qBook.marketsLength(), 0);
        _deployMarket(address(avax), address(usdc), 0);
        assertEq(qBook.marketsLength(), 1);
        _deployMarket(address(btc), address(usdc), 0);
        assertEq(qBook.marketsLength(), 2);
    }

    function test_queueBook_getMarket_returnsFactoryMarket() public {
        address marketAddr = _deployMarket(address(avax), address(usdc), 0);
        assertEq(qBook.getMarket(address(usdc), address(avax)), marketAddr);
    }

    function test_queueBook_getMarket_returnsZeroForUnknownPair() public view {
        assertEq(qBook.getMarket(address(usdc), address(avax)), address(0));
    }

    function test_queueBook_getAllMarkets() public {
        _deployMarket(address(avax), address(usdc), 0);
        _deployMarket(address(btc), address(usdc), 0);

        IQBookRouter.MarketInfo[] memory all = qBook.getAllMarkets();
        assertEq(all.length, 2);
        assertEq(all[0].tokenOut, address(avax));
        assertEq(all[1].tokenOut, address(btc));
    }

    // -------------------------------------------------------------------------
    // QBookRouter — quote
    // -------------------------------------------------------------------------

    function test_queueBook_quote_avaxUsdc() public {
        address marketAddr = _deployMarket(address(avax), address(usdc), 0);
        // Seed liquidity so quote has depth to return a non-zero result.
        _placeMakerOrder(address(avax), marketAddr, maker, 1e18);

        // 50 USDC @ $50/AVAX → 1 AVAX
        (uint256 amountOut, uint256 fee) = qBook.quote(address(usdc), address(avax), 50e6);
        assertEq(fee, 0);
        assertEq(amountOut, 1e18);
    }

    function test_queueBook_quote_reverts_marketNotFound() public {
        vm.expectRevert(abi.encodeWithSelector(IQBookRouter.MarketNotFound.selector, address(usdc), address(avax)));
        qBook.quote(address(usdc), address(avax), 50e6);
    }

    // -------------------------------------------------------------------------
    // QBookRouter — swap (end-to-end)
    // -------------------------------------------------------------------------

    function test_queueBook_swap_endToEnd() public {
        address marketAddr = _deployMarket(address(avax), address(usdc), 0);

        // Maker places order.
        _placeMakerOrder(address(avax), marketAddr, maker, 2e18);

        // Taker executes via QBookRouter.
        uint256 takerUsdcBefore = usdc.balanceOf(taker);
        uint256 takerAvaxBefore = avax.balanceOf(taker);

        vm.startPrank(taker);
        usdc.approve(address(qBook), 100e6);
        uint256 avaxOut = qBook.swap(address(usdc), address(avax), 100e6, 1e18, taker);
        vm.stopPrank();

        assertEq(avaxOut, 2e18);
        assertEq(avax.balanceOf(taker) - takerAvaxBefore, 2e18);
        assertEq(takerUsdcBefore - usdc.balanceOf(taker), 100e6);
    }

    function test_queueBook_swap_reverts_insufficientOutput() public {
        address marketAddr = _deployMarket(address(avax), address(usdc), 100); // 1 BIP fee

        _placeMakerOrder(address(avax), marketAddr, maker, 10e18);

        vm.startPrank(taker);
        usdc.approve(address(qBook), 100e6);
        // minAmountOut = 2e18, but with 1 BIP fee output is slightly less.
        vm.expectRevert(abi.encodeWithSelector(IQBookRouter.InsufficientOutput.selector, 2e18 - 2e18 / 10_000, 2e18));
        qBook.swap(address(usdc), address(avax), 100e6, 2e18, taker);
        vm.stopPrank();
    }

    function test_queueBook_swap_reverts_marketNotFound() public {
        vm.startPrank(taker);
        usdc.approve(address(qBook), 100e6);
        vm.expectRevert(abi.encodeWithSelector(IQBookRouter.MarketNotFound.selector, address(usdc), address(avax)));
        qBook.swap(address(usdc), address(avax), 100e6, 0, taker);
        vm.stopPrank();
    }

    /// @dev Two markets (AVAX/USDC and WBTC/USDC) coexist; each routes independently.
    function test_queueBook_multipleMarkets_independentRouting() public {
        address avaxMarket = _deployMarket(address(avax), address(usdc), 0);
        address btcMarket = _deployMarket(address(btc), address(usdc), 0);

        _placeMakerOrder(address(avax), avaxMarket, maker, 2e18); // 2 AVAX
        _placeMakerOrder(address(btc), btcMarket, maker, 1e8); // 1 WBTC

        // Swap USDC → AVAX via QBookRouter.
        vm.startPrank(taker);
        usdc.approve(address(qBook), type(uint256).max);
        uint256 avaxOut = qBook.swap(address(usdc), address(avax), 100e6, 0, taker);
        assertEq(avaxOut, 2e18);

        // Swap USDC → WBTC via QBookRouter.
        uint256 btcOut = qBook.swap(address(usdc), address(btc), 100_000e6, 0, taker);
        assertEq(btcOut, 1e8);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // ChainlinkPriceProvider: 16-decimal feed (edge case)
    // -------------------------------------------------------------------------

    function test_priceProvider_16decimal_feed() public {
        MockChainlinkFeed feed16 = new MockChainlinkFeed(16, 50e16); // $50, 16 decimals
        flagsRegistry.setFlag(address(feed16), true);
        vm.prank(owner);
        priceProvider.registerFeed(address(avax), address(feed16), 3600);

        uint256 price = priceProvider.getPrice(address(usdc), address(avax));
        assertEq(price, 50e18);
    }
}
