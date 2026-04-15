// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IERC20Metadata } from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import { IMarket } from "./interfaces/IMarket.sol";
import { IMarketFactory } from "./interfaces/IMarketFactory.sol";
import { IPriceProvider } from "./interfaces/IPriceProvider.sol";

/// @title Market
/// @notice FIFO order-queue market where makers deposit tokenOut and takers pay tokenIn.
///         Prices are determined by an on-chain oracle (PriceProvider) at swap time.
///
/// @dev Architecture notes:
///   - Orders form a doubly linked list; `head` always points to the oldest unfilled order.
///   - Each swap walks the queue from `head` and updates `filled` + `received` on every order
///     it touches. This keeps claimOrder/cancelOrder trivial: just transfer `received`.
///   - Push-transfer pattern: takers transfer tokenIn to this contract before calling swap().
///     The diff-based _tokenInTransferIn() detects the incoming amount.
///   - Fee divisor is 1_000_000 so fees can be set below 1 BIP (100 units = 1 BIP).
///   - minOrderValue is denominated in USD (18 decimals) and checked via oracle at placement time.
///   - Order IDs use uint48, supporting up to ~281 trillion orders per market.
///   - The deploying factory is the immutable admin; all configuration calls flow through the factory.
///   - The fee collector address is sourced from the factory at swap time so it is always current.
contract Market is IMarket, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // -------------------------------------------------------------------------
    // Constants
    // -------------------------------------------------------------------------

    /// @notice Denominator for fee calculations. 100 units = 1 BIP (0.01%).
    uint256 public constant FEE_DIVISOR = 1_000_000;

    /// @notice Maximum order ID value (uint48 max).
    uint48 public constant MAX_ORDER_ID = type(uint48).max;

    // -------------------------------------------------------------------------
    // Types
    // -------------------------------------------------------------------------

    /// @notice Order stored in the queue.
    /// @dev Tightly packed into 2 storage slots + one address slot:
    ///   Slot 1: deposit (128) + filled (128)
    ///   Slot 2: received (128) + prev (48) + next (48)
    ///   Slot 3: owner (160)
    struct Order {
        uint128 deposit; // tokenOut deposited by maker (fixed at placement)
        uint128 filled; // tokenOut consumed by swaps so far
        uint128 received; // tokenIn earned from swaps so far
        uint48 prev; // previous order ID in linked list
        uint48 next; // next order ID in linked list
        address owner; // maker address
    }

    /// @notice Parameters for constructing a Market.
    /// @dev `factory` is the immutable admin authority and the source of the global fee collector
    ///      address at swap time.
    struct MarketSettings {
        address tokenOut;
        address tokenIn;
        address priceProvider;
        address factory;
        uint256 swapFee;
        uint256 minOrderValue;
        bool ordersEnabled;
        bool swapEnabled;
    }

    // -------------------------------------------------------------------------
    // Immutables
    // -------------------------------------------------------------------------

    address internal immutable TOKEN_OUT;
    address internal immutable TOKEN_IN;
    IPriceProvider internal immutable PRICE_PROVIDER;

    /// @notice The factory that deployed this market. The sole admin authority, enforced by the
    ///         `onlyFactory` modifier. Also the source of the global fee collector address.
    address public immutable FACTORY;

    /// @dev Decimal count of tokenOut. Used in price conversion math.
    uint256 internal immutable TOKEN_OUT_DECIMALS;

    /// @dev Decimal count of tokenIn. Used in price conversion math.
    uint256 internal immutable TOKEN_IN_DECIMALS;

    // -------------------------------------------------------------------------
    // State
    // -------------------------------------------------------------------------

    /// @notice All orders ever created. Index 0 is the sentinel (never filled, never removed).
    Order[] public orders;

    /// @notice ID of the oldest not-yet-fully-filled order. 0 means queue is empty.
    uint48 public head;

    /// @notice ID of the most recently placed order (tail of the linked list).
    uint48 public tail;

    /// @notice Tracked tokenIn balance for push-transfer accounting.
    uint256 public tokenInBalance;

    /// @notice Fee charged on swaps. 100 units = 1 BIP (0.01%). Deducted from tokenOut.
    uint256 public swapFee;

    /// @notice Minimum order value denominated in USD (18 decimals). 0 disables the check.
    uint256 public minOrderValue;

    /// @notice Whether new orders can be placed.
    bool public ordersEnabled;

    /// @notice Whether swapping is enabled.
    bool public swapEnabled;

    /// @notice Order IDs grouped by order owner.
    /// @dev Unfilled-cancelled order IDs are removed from this list.
    mapping(address owner => uint256[] ids) private userOrderIds;

    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------

    event UpdateSwapFee(uint256 oldValue, uint256 newValue);
    event UpdateMinOrderValue(uint256 oldValue, uint256 newValue);
    event UpdateOrdersEnabled(bool newValue);
    event UpdateSwapEnabled(bool newValue);

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    error InvalidFee(uint256 fee, uint256 maxFee);
    error InvalidAddress();
    error NoChange();
    error OrderCountExceeded();
    error OnlyFactory();

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------

    constructor(
        MarketSettings memory s
    ) {
        if (s.tokenOut == address(0) || s.tokenIn == address(0)) revert InvalidAddress();
        if (s.priceProvider == address(0)) revert InvalidAddress();
        if (s.factory == address(0)) revert InvalidAddress();
        if (s.swapFee >= FEE_DIVISOR) revert InvalidFee(s.swapFee, FEE_DIVISOR - 1);

        TOKEN_OUT = s.tokenOut;
        TOKEN_IN = s.tokenIn;
        PRICE_PROVIDER = IPriceProvider(s.priceProvider);
        FACTORY = s.factory;
        swapFee = s.swapFee;
        minOrderValue = s.minOrderValue;
        ordersEnabled = s.ordersEnabled;
        swapEnabled = s.swapEnabled;

        TOKEN_OUT_DECIMALS = IERC20Metadata(s.tokenOut).decimals();
        TOKEN_IN_DECIMALS = IERC20Metadata(s.tokenIn).decimals();

        // Push sentinel (index 0); never used as a real order.
        orders.push(Order({ deposit: 0, filled: 0, received: 0, prev: 0, next: 1, owner: address(0) }));
    }

    // -------------------------------------------------------------------------
    // Modifiers
    // -------------------------------------------------------------------------

    modifier onlyFactory() {
        _checkFactory();
        _;
    }

    modifier whenOrdersEnabled() {
        _checkOrdersEnabled();
        _;
    }

    modifier whenSwapEnabled() {
        _checkSwapEnabled();
        _;
    }

    // -------------------------------------------------------------------------
    // External — read
    // -------------------------------------------------------------------------

    /// @inheritdoc IMarket
    function tokenOut() external view override returns (address) {
        return TOKEN_OUT;
    }

    /// @inheritdoc IMarket
    function tokenIn() external view override returns (address) {
        return TOKEN_IN;
    }

    /// @notice The shared PriceProvider used for oracle pricing.
    function priceProvider() external view returns (address) {
        return address(PRICE_PROVIDER);
    }

    /// @notice The address that receives swap fees. Sourced from the factory at call time.
    function feeCollector() external view returns (address) {
        return IMarketFactory(FACTORY).feeCollector();
    }

    /// @inheritdoc IMarket
    function userOrderCount(
        address owner
    ) external view override returns (uint256) {
        return userOrderIds[owner].length;
    }

    /// @inheritdoc IMarket
    function userOrders(
        address owner,
        uint256 cursor,
        uint256 size
    ) external view override returns (uint256[] memory ids, uint256 nextCursor) {
        uint256 count = userOrderIds[owner].length;
        if (cursor >= count || size == 0) return (new uint256[](0), count);

        uint256 remaining = count - cursor;
        uint256 pageSize = size < remaining ? size : remaining;
        ids = new uint256[](pageSize);

        for (uint256 i = 0; i < pageSize; ++i) {
            ids[i] = userOrderIds[owner][cursor + i];
        }

        nextCursor = cursor + pageSize;
    }

    /// @inheritdoc IMarket
    function quote(
        uint256 amountIn
    ) external view override returns (uint256 amountOut, uint256 fee) {
        if (amountIn == 0) return (0, 0);
        uint256 price = PRICE_PROVIDER.getPrice(TOKEN_IN, TOKEN_OUT);
        uint256 gross = _tokenInToTokenOut(amountIn, price);
        if (gross > availableLiquidity()) return (0, 0);
        fee = _calculateFee(gross);
        amountOut = gross - fee;
    }

    /// @notice Maximum tokenIn that can be swapped given current queued liquidity.
    /// @return maxIn Maximum tokenIn amount (conservative — guaranteed not to revert).
    function maxSwapAmountIn() external view returns (uint256 maxIn) {
        uint256 liq = availableLiquidity();
        if (liq == 0) return 0;
        uint256 price = PRICE_PROVIDER.getPrice(TOKEN_IN, TOKEN_OUT);
        return _tokenOutToTokenIn(liq, price);
    }

    // -------------------------------------------------------------------------
    // External — write
    // -------------------------------------------------------------------------

    /// @inheritdoc IMarket
    function placeOrder(
        uint128 amount
    ) external override whenOrdersEnabled nonReentrant returns (uint256 orderId) {
        if (amount == 0) revert ZeroAmount();

        // Check minimum order value via oracle (USD, 18 decimals).
        if (minOrderValue > 0) {
            uint256 usdPrice = PRICE_PROVIDER.getUsdPrice(TOKEN_OUT);
            uint256 value = (uint256(amount) * usdPrice) / (10 ** TOKEN_OUT_DECIMALS);
            if (value < minOrderValue) revert OrderBelowMinValue(value, minOrderValue);
        }

        uint256 balanceBefore = IERC20(TOKEN_OUT).balanceOf(address(this));
        IERC20(TOKEN_OUT).safeTransferFrom(msg.sender, address(this), amount);
        uint128 received = uint128(IERC20(TOKEN_OUT).balanceOf(address(this)) - balanceBefore);
        if (received != amount) revert UnsupportedToken();

        // Enforce uint48 order ID ceiling.
        orderId = orders.length;
        if (orderId > uint256(MAX_ORDER_ID)) revert OrderCountExceeded();

        // orderId <= MAX_ORDER_ID (= type(uint48).max) verified above; masking is safe.
        uint48 id = uint48(orderId & uint256(MAX_ORDER_ID));
        uint48 prevTail = tail;

        orders.push(
            Order({ deposit: received, filled: 0, received: 0, prev: prevTail, next: id + 1, owner: msg.sender })
        );
        userOrderIds[msg.sender].push(orderId);

        orders[prevTail].next = id;
        tail = id;

        // If this is the first real order, set head.
        if (head == 0) head = id;

        emit OrderPlaced(orderId, msg.sender, amount);
    }

    /// @inheritdoc IMarket
    function cancelOrder(
        uint256 orderId
    ) external override nonReentrant {
        Order storage order = orders[orderId];
        if (order.owner != msg.sender) revert Unauthorized();

        uint128 filled = order.filled;
        uint128 deposit = order.deposit;

        if (deposit > 0 && filled == deposit) revert OrderAlreadyFilled();

        uint128 depositRefund = deposit - filled;
        uint128 receivedTransferred = order.received;

        // Splice out only if completely unfilled.
        // A partially filled order is always at head; setting deposit = filled
        // makes unfilled == 0 so the swap loop skips and evicts it naturally.
        if (filled == 0) {
            _spliceOut(orderId);
            _removeUserOrderId(msg.sender, orderId);
        } else {
            order.deposit = filled;
        }

        order.received = 0;

        if (depositRefund > 0) IERC20(TOKEN_OUT).safeTransfer(msg.sender, depositRefund);
        if (receivedTransferred > 0) {
            tokenInBalance -= receivedTransferred;
            IERC20(TOKEN_IN).safeTransfer(msg.sender, receivedTransferred);
        }

        emit OrderCancelled(orderId, msg.sender, depositRefund, receivedTransferred);
    }

    /// @inheritdoc IMarket
    function claimOrder(
        uint256 orderId
    ) external override nonReentrant {
        Order storage order = orders[orderId];
        if (order.filled != order.deposit || order.deposit == 0) revert OrderNotFilled();

        address owner = order.owner;
        uint128 received = order.received;

        order.received = 0;

        tokenInBalance -= received;
        IERC20(TOKEN_IN).safeTransfer(owner, received);

        emit OrderClaimed(orderId, owner, received);
    }

    /// @inheritdoc IMarket
    function swap(
        address receiver
    ) external override whenSwapEnabled nonReentrant returns (uint256 amountOut) {
        uint256 tokenInReceived = _tokenInTransferIn();
        if (tokenInReceived == 0) revert ZeroAmount();

        uint256 price = PRICE_PROVIDER.getPrice(TOKEN_IN, TOKEN_OUT);
        uint256 gross = _tokenInToTokenOut(tokenInReceived, price);
        if (gross == 0) revert InsufficientLiquidity();

        uint256 fee = _calculateFee(gross);
        amountOut = gross - fee;

        uint256 remaining = gross;
        uint48 currentId = head;

        while (remaining > 0 && currentId < orders.length) {
            Order storage order = orders[currentId];
            uint48 next = order.next;
            uint128 deposit = order.deposit;
            uint128 filled = order.filled;
            uint128 unfilled = deposit - filled;

            if (unfilled == 0) {
                head = next;
                currentId = next;
                continue;
            }

            // fill is min(unfilled, remaining). unfilled is uint128, so fill always fits uint128.
            uint128 fill;
            if (remaining >= uint256(unfilled)) {
                fill = unfilled;
            } else {
                fill = uint128(remaining & type(uint128).max);
            }

            filled += fill;
            order.filled = filled;
            order.received += uint128(_tokenOutToTokenIn(fill, price));
            remaining -= fill;

            if (filled == deposit) {
                head = next;
                currentId = next;
            } else {
                break;
            }
        }

        if (remaining > 0) revert InsufficientLiquidity();

        IERC20(TOKEN_OUT).safeTransfer(receiver, amountOut);
        if (fee > 0) IERC20(TOKEN_OUT).safeTransfer(IMarketFactory(FACTORY).feeCollector(), fee);

        emit Swap(msg.sender, receiver, tokenInReceived, amountOut);
    }

    // -------------------------------------------------------------------------
    // External — admin
    // -------------------------------------------------------------------------

    /// @notice Update the swap fee. Max value is FEE_DIVISOR - 1.
    /// @dev Only callable by the factory via the factory's setMarketSwapFee forwarder.
    function updateSwapFee(
        uint256 newFee
    ) external onlyFactory {
        if (newFee >= FEE_DIVISOR) revert InvalidFee(newFee, FEE_DIVISOR - 1);
        if (newFee == swapFee) revert NoChange();
        emit UpdateSwapFee(swapFee, newFee);
        swapFee = newFee;
    }

    /// @notice Update the minimum order value (USD, 18 decimals). 0 disables the check.
    /// @dev Only callable by the factory via the factory's setMarketMinOrderValue forwarder.
    function updateMinOrderValue(
        uint256 newValue
    ) external onlyFactory {
        if (newValue == minOrderValue) revert NoChange();
        emit UpdateMinOrderValue(minOrderValue, newValue);
        minOrderValue = newValue;
    }

    /// @notice Enable or disable order placement.
    /// @dev Only callable by the factory via the factory's setMarketOrdersEnabled forwarder.
    function updateOrdersEnabled(
        bool enabled
    ) external onlyFactory {
        if (enabled == ordersEnabled) revert NoChange();
        ordersEnabled = enabled;
        emit UpdateOrdersEnabled(enabled);
    }

    /// @notice Enable or disable swapping.
    /// @dev Only callable by the factory via the factory's setMarketSwapEnabled forwarder.
    function updateSwapEnabled(
        bool enabled
    ) external onlyFactory {
        if (enabled == swapEnabled) revert NoChange();
        swapEnabled = enabled;
        emit UpdateSwapEnabled(enabled);
    }

    // -------------------------------------------------------------------------
    // Public
    // -------------------------------------------------------------------------

    /// @notice Return total unfilled `tokenOut` liquidity currently queued in active orders.
    /// @dev Only head can be partially filled; all later orders have `filled == 0`.
    /// @return total Sum of unfilled tokenOut across all active orders in the queue.
    function availableLiquidity() public view override returns (uint256 total) {
        uint48 currentId = head;
        bool isHead = true;
        while (currentId != 0 && currentId < orders.length) {
            Order storage order = orders[currentId];
            total += isHead ? order.deposit - order.filled : order.deposit;
            isHead = false;
            currentId = order.next;
        }
    }

    // -------------------------------------------------------------------------
    // Internal
    // -------------------------------------------------------------------------

    function _checkFactory() internal view {
        if (msg.sender != FACTORY) revert OnlyFactory();
    }

    function _checkOrdersEnabled() internal view {
        if (!ordersEnabled) revert OrdersDisabled();
    }

    function _checkSwapEnabled() internal view {
        if (!swapEnabled) revert SwapDisabled();
    }

    /// @dev Detects tokenIn pushed to this contract since the last accounting checkpoint.
    function _tokenInTransferIn() internal returns (uint256 received) {
        uint256 current = IERC20(TOKEN_IN).balanceOf(address(this));
        received = current - tokenInBalance;
        tokenInBalance = current;
    }

    /// @dev Convert tokenIn smallest units -> tokenOut smallest units using an 18-decimal price.
    ///      price = (1 whole tokenOut) in tokenIn terms, 18 decimals.
    ///      amountOut = amountIn * 10^(18 + tokenOutDecimals - tokenInDecimals) / price
    function _tokenInToTokenOut(
        uint256 amountIn,
        uint256 price
    ) internal view returns (uint256) {
        if (TOKEN_OUT_DECIMALS >= TOKEN_IN_DECIMALS) {
            return (amountIn * (10 ** (18 + TOKEN_OUT_DECIMALS - TOKEN_IN_DECIMALS))) / price;
        } else {
            return (amountIn * (10 ** 18)) / price / (10 ** (TOKEN_IN_DECIMALS - TOKEN_OUT_DECIMALS));
        }
    }

    /// @dev Convert tokenOut smallest units -> tokenIn smallest units using an 18-decimal price.
    ///      amountIn = amountOut * price / 10^(18 + tokenOutDecimals - tokenInDecimals)
    function _tokenOutToTokenIn(
        uint256 amountOut,
        uint256 price
    ) internal view returns (uint256) {
        if (TOKEN_OUT_DECIMALS >= TOKEN_IN_DECIMALS) {
            return (amountOut * price) / (10 ** (18 + TOKEN_OUT_DECIMALS - TOKEN_IN_DECIMALS));
        } else {
            return (amountOut * price * (10 ** (TOKEN_IN_DECIMALS - TOKEN_OUT_DECIMALS))) / (10 ** 18);
        }
    }

    /// @dev Calculate the fee to deduct from a gross tokenOut amount.
    function _calculateFee(
        uint256 gross
    ) internal view returns (uint256) {
        return (gross * swapFee) / FEE_DIVISOR;
    }

    /// @dev Remove an unfilled order from the doubly linked list.
    function _spliceOut(
        uint256 orderId
    ) internal {
        Order storage order = orders[orderId];
        uint48 prevId = order.prev;
        uint48 nextId = order.next;

        orders[prevId].next = nextId;

        if (nextId < orders.length) {
            orders[nextId].prev = prevId;
        }

        // Casting tail/head to uint256 for comparison avoids unsafe narrowing cast.
        if (orderId == uint256(tail)) {
            tail = prevId;
        }
        if (orderId == uint256(head)) {
            head = nextId;
        }
    }

    /// @dev Remove an order ID from a user's order index while preserving order.
    function _removeUserOrderId(
        address owner,
        uint256 orderId
    ) internal {
        uint256[] storage ids = userOrderIds[owner];
        uint256 length = ids.length;
        for (uint256 i = 0; i < length; ++i) {
            if (ids[i] == orderId) {
                for (uint256 j = i; j + 1 < length; ++j) {
                    ids[j] = ids[j + 1];
                }
                ids.pop();
                break;
            }
        }
    }
}
