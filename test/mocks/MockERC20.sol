// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @dev Minimal ERC20 for testing. Allows arbitrary decimals and free minting.
contract MockERC20 is ERC20 {
    // forge-lint: disable-next-line(screaming-snake-case-immutable)
    uint8 private immutable _decimals;

    constructor(
        string memory name,
        string memory symbol,
        uint8 decimals_
    ) ERC20(name, symbol) {
        _decimals = decimals_;
    }

    function decimals() public view override returns (uint8) {
        return _decimals;
    }

    function mint(
        address to,
        uint256 amount
    ) external {
        _mint(to, amount);
    }
}

/// @dev ERC20 that silently burns a fixed fee on every transfer, simulating fee-on-transfer tokens.
contract FeeOnTransferERC20 is MockERC20 {
    uint256 public immutable FEE;

    constructor(
        string memory name,
        string memory symbol,
        uint8 decimals_,
        uint256 fee_
    ) MockERC20(name, symbol, decimals_) {
        FEE = fee_;
    }

    function _update(
        address from,
        address to,
        uint256 value
    ) internal override {
        uint256 burned = from == address(0) ? 0 : FEE;
        super._update(from, to, value - burned);
        if (burned > 0) super._update(from, address(0), burned);
    }
}
