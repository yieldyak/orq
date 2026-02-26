// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

/// @dev Minimal Chainlink AggregatorV3 mock. Allows price and updatedAt to be set freely.
contract MockChainlinkFeed {
    uint8 public decimals;
    int256 public answer;
    uint256 public updatedAt;

    constructor(
        uint8 decimals_,
        int256 initialAnswer
    ) {
        decimals = decimals_;
        answer = initialAnswer;
        updatedAt = block.timestamp;
    }

    function setAnswer(
        int256 newAnswer
    ) external {
        answer = newAnswer;
        updatedAt = block.timestamp;
    }

    function setUpdatedAt(
        uint256 timestamp
    ) external {
        updatedAt = timestamp;
    }

    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer_, uint256 startedAt, uint256 updatedAt_, uint80 answeredInRound)
    {
        return (1, answer, block.timestamp, updatedAt, 1);
    }
}
