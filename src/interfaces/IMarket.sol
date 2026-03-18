// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

/// @title IMarket
/// @notice External interface for a qBook market (order queue + swap).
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

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    error OrdersDisabled();
    error SwapDisabled();
    error Unauthorized();
    error OrderAlreadyFilled();
    error OrderNotFilled();
    error OrderBelowMinValue(uint256 value, uint256 minValue);
    error InsufficientLiquidity();
    error ZeroAmount();
    error UnsupportedToken();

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
