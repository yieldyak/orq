// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import { Test } from "forge-std/Test.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import { Market } from "../../src/Market.sol";
import { MarketFactory } from "../../src/MarketFactory.sol";
import { OrqRouter } from "../../src/OrqRouter.sol";
import { ChainlinkPriceProvider } from "../../src/ChainlinkPriceProvider.sol";

/// @title AvalancheForkBase
/// @notice Shared Avalanche C-Chain fork harness. Deploys fresh protocol contracts on top of the
///         fork so tests run against live token contracts and Chainlink feeds without mocks.
abstract contract AvalancheForkBase is Test {
    using SafeERC20 for IERC20;
    // -------------------------------------------------------------------------
    // Live Avalanche C-Chain addresses
    // -------------------------------------------------------------------------

    address internal constant WAVAX_ADDR = 0xB31f66AA3C1e785363F0875A1B74E27b85FD66c7;
    address internal constant USDC_ADDR = 0xB97EF9Ef8734C71904D8002F8b6Bc66Dd9c48a6E;
    address internal constant AVAX_USD_FEED = 0x0A77230d17318075983913bC2145DB16C7366156;
    address internal constant USDC_USD_FEED = 0xF096872672F44d6EBA71458D74fe67F9a77a23B9;

    // 48 hours: safely above the 24 h USDC/USD heartbeat and the 30 min AVAX/USD heartbeat.
    uint32 internal constant STALENESS_THRESHOLD = 172_800;

    // -------------------------------------------------------------------------
    // Actors
    // -------------------------------------------------------------------------

    address internal owner = makeAddr("owner");
    address internal feeCollector = makeAddr("feeCollector");
    address internal maker = makeAddr("maker");
    address internal taker = makeAddr("taker");

    // -------------------------------------------------------------------------
    // Protocol contracts (deployed fresh on top of the fork)
    // -------------------------------------------------------------------------

    ChainlinkPriceProvider internal priceProvider;
    MarketFactory internal factory;
    OrqRouter internal orqRouter;
    address internal marketAddr;
    Market internal market;

    // -------------------------------------------------------------------------
    // setUp
    // -------------------------------------------------------------------------

    function setUp() public virtual {
        vm.createSelectFork("avalanche");

        priceProvider = new ChainlinkPriceProvider(owner);

        vm.startPrank(owner);
        priceProvider.registerFeed(WAVAX_ADDR, AVAX_USD_FEED, STALENESS_THRESHOLD);
        priceProvider.registerFeed(USDC_ADDR, USDC_USD_FEED, STALENESS_THRESHOLD);
        vm.stopPrank();

        factory = new MarketFactory(owner, address(priceProvider), feeCollector);
        orqRouter = new OrqRouter(owner, address(factory));

        // tokenIn = USDC (takers pay / makers claim), tokenOut = WAVAX (makers deposit / takers receive)
        vm.prank(owner);
        marketAddr = factory.deployMarket(USDC_ADDR, WAVAX_ADDR, 0, 0);
        market = Market(marketAddr);

        // Fund actors directly via Foundry's deal cheatcode; no need to wrap native AVAX.
        deal(WAVAX_ADDR, maker, 1000e18);
        deal(USDC_ADDR, taker, 100_000e6);
    }

    // -------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------

    /// @dev Place a WAVAX maker order. Approves the market and calls placeOrder as maker.
    function _placeOrder(
        uint128 amount
    ) internal returns (uint256 orderId) {
        vm.startPrank(maker);
        IERC20(WAVAX_ADDR).approve(marketAddr, amount);
        orderId = market.placeOrder(amount);
        vm.stopPrank();
    }

    /// @dev Execute a direct market swap using the push-transfer pattern.
    ///      Taker transfers USDC to the market, then calls swap().
    function _directSwap(
        uint256 usdcIn
    ) internal returns (uint256 wavaxOut) {
        vm.startPrank(taker);
        IERC20(USDC_ADDR).safeTransfer(marketAddr, usdcIn);
        wavaxOut = market.swap(taker);
        vm.stopPrank();
    }

    /// @dev Execute a swap via OrqRouter. Router pulls USDC from taker via transferFrom.
    function _routerSwap(
        uint256 usdcIn,
        uint256 minWavaxOut
    ) internal returns (uint256 wavaxOut) {
        vm.startPrank(taker);
        IERC20(USDC_ADDR).approve(address(orqRouter), usdcIn);
        wavaxOut = orqRouter.swap(USDC_ADDR, WAVAX_ADDR, usdcIn, minWavaxOut, taker);
        vm.stopPrank();
    }

    /// @dev Compute the WAVAX amount (18 dec) that a given USDC input produces at the live oracle
    ///      price, using the same floor division as Market._tokenInToTokenOut.
    ///      Placing an order for this amount guarantees that swapping `usdcIn` fully fills it.
    function _wavaxForUsdc(
        uint256 usdcIn
    ) internal view returns (uint128 wavaxOut) {
        uint256 price = priceProvider.getPrice(USDC_ADDR, WAVAX_ADDR);
        // Market formula: amountOut = amountIn * 10^(18 + tokenOutDec - tokenInDec) / price
        //                           = usdcIn * 10^(18 + 18 - 6) / price
        //                           = usdcIn * 1e30 / price
        wavaxOut = uint128((usdcIn * 1e30) / price);
    }

    /// @dev Inverse of _wavaxForUsdc: compute the USDC input (6 dec) required to purchase
    ///      `wavaxOut` WAVAX at the live oracle price, using ceiling division so the result is
    ///      always sufficient to fully fill `wavaxOut`.
    ///      usdcIn = wavaxOut * price / 1e30  (inverse of Market._tokenInToTokenOut)
    function _usdcForWavax(
        uint256 wavaxOut
    ) internal view returns (uint256 usdcIn) {
        uint256 price = priceProvider.getPrice(USDC_ADDR, WAVAX_ADDR);
        // Ceiling division ensures the computed USDC is always enough to buy wavaxOut.
        usdcIn = (wavaxOut * price + 1e30 - 1) / 1e30;
    }
}
