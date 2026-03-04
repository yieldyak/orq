// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

/// @dev Minimal Chainlink Flags mock that marks feed proxies as official/non-official.
contract MockChainlinkFlags {
    mapping(address feed => bool isOfficial) internal _flags;

    function setFlag(
        address subject,
        bool enabled
    ) external {
        _flags[subject] = enabled;
    }

    function getFlag(
        address subject
    ) external view returns (bool) {
        return _flags[subject];
    }
}
