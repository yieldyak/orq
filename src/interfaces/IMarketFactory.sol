// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

/// @title IMarketFactory
/// @notice Minimal interface consumed by Market to resolve the global fee collector.
interface IMarketFactory {
    /// @notice The address that receives swap fees across all markets.
    function feeCollector() external view returns (address);
}
