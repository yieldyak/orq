// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

/// @title IMarket
/// @notice External interface for an orq market (order queue + swap).
interface IMarket {
    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------

    /// @notice Emitted when a new order is placed in the queue.
    event OrderPlaced(uint256 indexed orderId, address indexed maker, uint128 amount);

    /// @notice Emitted when an order is fully claimed by its owner.
    event OrderClaimed(uint256 indexed orderId, address indexed owner, uint128 received);

    /// @notice Emitted when an order is cancelled (fully or partially filled).
    event OrderCancelled(
        uint256 indexed orderId, address indexed owner, uint128 depositRefund, uint128 receivedTransferred
    );

    /// @notice Emitted on every swap.
    event Swap(address indexed sender, address indexed receiver, uint256 tokenInAmount, uint256 tokenOutAmount);

    /// @notice Emitted when the market swap fee is updated.
    event UpdateSwapFee(uint256 oldValue, uint256 newValue);

    /// @notice Emitted when the minimum order value (USD, 18 decimals) is updated.
    event UpdateMinOrderValue(uint256 oldValue, uint256 newValue);

    /// @notice Emitted when order placement is enabled or disabled.
    event UpdateOrdersEnabled(bool newValue);

    /// @notice Emitted when swapping is enabled or disabled.
    event UpdateSwapEnabled(bool newValue);

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    /// @notice Raised when new orders cannot be placed because the market has paused orders.
    error OrdersDisabled();

    /// @notice Raised when a swap is attempted while swapping is disabled on this market.
    error SwapDisabled();

    /// @notice Raised when the caller is not allowed to perform the action (e.g. not the order owner).
    error Unauthorized();

    /// @notice Raised when cancel is called on an order that is already fully filled.
    error OrderAlreadyFilled();

    /// @notice Raised when claim is called before the order is fully filled with tokenOut.
    error OrderNotFilled();

    /// @notice Raised when a new order's USD value is below the configured minimum.
    /// @param value    Computed USD-normalised value of the order (18 decimals).
    /// @param minValue Configured minimum order value in USD (18 decimals).
    error OrderBelowMinValue(uint256 value, uint256 minValue);

    /// @notice Raised when the order queue cannot supply enough tokenOut for the requested swap or quote path.
    error InsufficientLiquidity();

    /// @notice Raised when a zero or empty amount is supplied where a positive amount is required.
    error ZeroAmount();

    /// @notice Raised when tokenOut behaviour is incompatible with the market (e.g. fee-on-transfer shortfall on deposit).
    error UnsupportedToken();

    /// @notice Raised when a proposed swap fee is out of bounds.
    /// @param fee The fee that was rejected.
    /// @param maxFee Maximum allowed fee (exclusive upper bound vs FEE_DIVISOR).
    error InvalidFee(uint256 fee, uint256 maxFee);

    /// @notice Raised when a required address argument is zero.
    error InvalidAddress();

    /// @notice Raised when an update would leave state unchanged.
    error NoChange();

    /// @notice Raised when the order ID space would be exceeded.
    error OrderCountExceeded();

    /// @notice Raised when the caller is not the deploying factory.
    error OnlyFactory();

    // -------------------------------------------------------------------------
    // Read functions
    // -------------------------------------------------------------------------

    /// @notice The token makers deposit and takers receive.
    function tokenOut() external view returns (address);

    /// @notice The token takers pay and makers ultimately claim.
    function tokenIn() external view returns (address);

    /// @notice Returns a quote for swapping `amountIn` of tokenIn.
    /// @return amountOut Amount of tokenOut the taker would receive (after fee).
    /// @return fee       Fee deducted in tokenOut units.
    function quote(
        uint256 amountIn
    ) external view returns (uint256 amountOut, uint256 fee);

    /// @notice Return total unfilled tokenOut liquidity across active queued orders.
    /// @dev Only the head order can be partially filled; subsequent active orders are unfilled.
    /// @return total Sum of unfilled tokenOut available in the order queue.
    function availableLiquidity() external view returns (uint256 total);

    /// @notice Returns the number of order IDs currently indexed for `owner`.
    /// @dev Unfilled-cancelled order IDs are removed from this index.
    /// @param owner Address to query.
    /// @return count Historical order count for `owner`.
    function userOrderCount(
        address owner
    ) external view returns (uint256 count);

    /// @notice Returns a paginated slice of indexed order IDs for `owner`.
    /// @dev IDs are returned in placement order (oldest to newest) after removals.
    /// @param owner Address to query.
    /// @param cursor Start index in the owner's order ID list.
    /// @param size Maximum number of IDs to return.
    /// @return ids Page of order IDs.
    /// @return nextCursor Cursor for the next page (`cursor + ids.length`).
    function userOrders(
        address owner,
        uint256 cursor,
        uint256 size
    ) external view returns (uint256[] memory ids, uint256 nextCursor);

    /// @notice The shared PriceProvider used for oracle pricing.
    /// @return provider Price provider contract address.
    function priceProvider() external view returns (address provider);

    /// @notice The address that receives swap fees (sourced from the factory at call time).
    /// @return collector Fee collector address.
    function feeCollector() external view returns (address collector);

    /// @notice Maximum tokenIn that can be swapped given current queued liquidity.
    /// @return maxIn Maximum tokenIn amount (conservative; guaranteed not to revert on swap).
    function maxSwapAmountIn() external view returns (uint256 maxIn);

    // -------------------------------------------------------------------------
    // Factory admin (only the deploying factory)
    // -------------------------------------------------------------------------

    /// @notice Update the swap fee. Max value is FEE_DIVISOR - 1.
    /// @param newFee New fee in FEE_DIVISOR units.
    function updateSwapFee(
        uint256 newFee
    ) external;

    /// @notice Update the minimum order value (USD, 18 decimals). 0 disables the check.
    /// @param newValue New minimum order value.
    function updateMinOrderValue(
        uint256 newValue
    ) external;

    /// @notice Enable or disable order placement.
    /// @param enabled True to allow new orders.
    function updateOrdersEnabled(
        bool enabled
    ) external;

    /// @notice Enable or disable swapping.
    /// @param enabled True to allow swaps.
    function updateSwapEnabled(
        bool enabled
    ) external;

    // -------------------------------------------------------------------------
    // Write functions
    // -------------------------------------------------------------------------

    /// @notice Place a new order. Caller must have approved `amount` of tokenOut.
    /// @param  amount Amount of tokenOut to deposit.
    /// @return orderId The newly created order ID.
    function placeOrder(
        uint128 amount
    ) external returns (uint256 orderId);

    /// @notice Cancel an order. Returns unfilled tokenOut and any accrued tokenIn to the owner.
    /// @dev    Only the order owner may call this.
    /// @param  orderId The order to cancel.
    function cancelOrder(
        uint256 orderId
    ) external;

    /// @notice Claim a fully-filled order. Transfers `received` tokenIn to the order owner.
    /// @dev    Permissionless -- can be called by anyone (e.g. a keeper).
    /// @param  orderId The order to claim.
    function claimOrder(
        uint256 orderId
    ) external;

    /// @notice Execute a swap. The caller must transfer tokenIn to this contract before calling.
    /// @dev    Uses push-transfer pattern: tokenIn must already be on the contract balance.
    /// @param  receiver Address that receives the tokenOut.
    /// @return amountOut Amount of tokenOut sent to `receiver`.
    function swap(
        address receiver
    ) external returns (uint256 amountOut);
}
