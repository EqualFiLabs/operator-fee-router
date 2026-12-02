// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {MockERC20} from "../../mocks/MockTokens.sol";

contract MockDecimalsToken is MockERC20 {
    uint8 private immutable _decimals;

    constructor(uint8 decimals_) MockERC20("Decimals", "DEC") {
        _decimals = decimals_;
    }

    function decimals() public view override returns (uint8) {
        return _decimals;
    }
}

/// @dev Calls back into a target during `transfer` (outbound from the router).
contract MockReentrantOutToken is MockERC20 {
    address public target;
    bytes public data;
    bool public attempted;
    bool public succeeded;
    bytes public result;

    constructor() MockERC20("Reentrant Out", "ROUT") {}

    function setCallback(address target_, bytes calldata data_) external {
        target = target_;
        data = data_;
    }

    function transfer(address to, uint256 value) public override returns (bool) {
        bool transferred = super.transfer(to, value);
        if (target != address(0)) {
            attempted = true;
            (succeeded, result) = target.call(data);
        }
        return transferred;
    }
}

/// @dev Returns false instead of reverting when transfers are switched off.
contract MockFalseReturnToken is MockERC20 {
    bool public failing;

    constructor() MockERC20("False Return", "FALSE") {}

    function setFailing(bool failing_) external {
        failing = failing_;
    }

    function transfer(address to, uint256 value) public override returns (bool) {
        if (failing) return false;
        return super.transfer(to, value);
    }
}
