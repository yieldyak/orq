# orq

> [!WARNING]
> ORQ is an **unaudited prototype**. It is not intended for production use. Do not use it with real funds.

A FIFO order-queue protocol for oracle-priced token swaps on EVM chains. Makers deposit liquidity into a queue; takers consume it at a Chainlink-derived spot price, with fees deducted from the output.

## Architecture

```
ChainlinkPriceProvider  — shared oracle, aggregates Chainlink USD feeds into pair prices
MarketFactory           — admin-only factory; deploys and registers Market contracts
Market                  — per-pair order queue + swap execution engine
OrqRouter               — user-facing entrypoint; resolves markets and handles token transfers
```

```mermaid
flowchart LR
    Maker -->|"placeOrder (tokenOut)"| Market
    Taker -->|"swap (tokenIn)"| Router["OrqRouter"]
    Router -->|"transfer + swap()"| Market
    Market -->|"getPrice()"| Oracle["ChainlinkPriceProvider"]
    Factory["MarketFactory"] -->|"deploy"| Market
    Factory --> Router
```

## How It Works

### Makers

Makers provide liquidity by depositing `tokenOut` into a market queue:

1. `placeOrder(amount)` — transfers `tokenOut` from the maker and appends an order to the FIFO queue.
2. Orders are filled by incoming swaps in strict arrival order (oldest first).
3. Once fully filled, `claimOrder(orderId)` transfers the accrued `tokenIn` to the maker.
4. A partially or unfilled order can be cancelled at any time via `cancelOrder(orderId)`, which refunds the unfilled `tokenOut` and any `tokenIn` earned so far.

### Takers

Takers exchange `tokenIn` for `tokenOut` at the oracle-derived price:

1. Call `quote(tokenIn, tokenOut, amountIn)` on the router to preview output and fee.
2. Call `swap(tokenIn, tokenOut, amountIn, minAmountOut, receiver)` on the router with a slippage guard.
3. The router pulls `tokenIn` from the caller, forwards it to the market, and the market walks the queue to fill orders and deliver `tokenOut` to `receiver`.
4. A swap fee (in `tokenOut`) is deducted from the gross output and sent to the fee collector.

### Pricing

`ChainlinkPriceProvider` holds per-token Chainlink USD feeds. Pair prices are cross-rates:

```
price(tokenOut / tokenIn) = usdPrice(tokenOut) / usdPrice(tokenIn)
```

All prices are normalised to 18 decimals. Each feed has a configurable staleness threshold; stale or non-positive answers revert.

### Exchange-Rate Tokens

Tokens with a native exchange rate (e.g. sAVAX, savUSD, aiUSD) or directional fair-value differences (e.g. avUSD's 5 BIP redemption fee) are priced purely via their Chainlink USD spot feeds. Native staking rates, redemption fees, and wrapped-token exchange rates are not factored into pricing. A future `IPriceProvider` implementation could incorporate these rates for more accurate quoting.

### Fees

- Fee denominator: `1_000_000`. So `100 units = 1 BIP (0.01%)`, max `50_000 = 5%`.
- Fees are deducted from the gross `tokenOut` amount and transferred to `feeCollector`.
- The market owner can update `swapFee`, `feeCollector`, and `minOrderValue` at any time.

## Contracts

| Contract                 | Path                                | Description                                                                                   |
| ------------------------ | ----------------------------------- | --------------------------------------------------------------------------------------------- |
| `Market`                 | `src/Market.sol`                    | Core order queue. Stores orders in a doubly linked list. Executes swaps by walking head→tail. |
| `MarketFactory`          | `src/MarketFactory.sol`             | Deploys `Market` instances with validated params. Enforces one market per token pair.         |
| `OrqRouter`              | `src/OrqRouter.sol`                 | User entrypoint. Resolves markets via factory, pulls `tokenIn`, and calls `swap()`.           |
| `ChainlinkPriceProvider` | `src/ChainlinkPriceProvider.sol`    | Shared oracle. Derives cross-rates from per-token Chainlink USD feeds.                        |
| `IMarket`                | `src/interfaces/IMarket.sol`        | Interface for `Market` (events, errors, external functions).                                  |
| `IPriceProvider`         | `src/interfaces/IPriceProvider.sol` | Interface for oracle providers.                                                               |

## Development

```shell
forge build
forge test
forge test --match-test testFunctionName -vvvv
forge coverage
forge fmt
```
