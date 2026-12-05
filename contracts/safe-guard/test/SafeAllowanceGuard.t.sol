// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {SafeAllowanceGuard, SafeOperation} from "../src/SafeAllowanceGuard.sol";

interface Vm {
    function prank(address msgSender) external;
    function warp(uint256 newTimestamp) external;
}

contract SafeAllowanceGuardTest {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address internal constant SAFE = address(0x5AFE);
    address internal constant TOKEN = address(0x7000);
    address internal constant ALLOWED = address(0xBEEF);
    address internal constant BLOCKED = address(0xBAD);

    SafeAllowanceGuard internal guard;

    function setUp() public {
        vm.warp(1 days);
        guard = new SafeAllowanceGuard(SAFE, address(this), 100, 150);
        guard.setCounterparty(ALLOWED, true);
    }

    function testAllowsInPolicyApprove() public {
        _check(_approve(ALLOWED, 50));
        _after(true);
        require(guard.spentToday() == 50, "spend committed");
    }

    function testDeniesOverPerTransactionCap() public {
        bytes memory reason = _checkExpectRevert(_approve(ALLOWED, 101));
        require(_selector(reason) == SafeAllowanceGuard.PerTransactionCapExceeded.selector, "cap error");
    }

    function testDeniesNonAllowlistedSpender() public {
        bytes memory reason = _checkExpectRevert(_approve(BLOCKED, 10));
        require(_selector(reason) == SafeAllowanceGuard.CounterpartyNotAllowed.selector, "allowlist error");
    }

    function testDailyCapAccumulation() public {
        _check(_approve(ALLOWED, 100));
        _after(true);

        bytes memory reason = _checkExpectRevert(_approve(ALLOWED, 60));
        require(_selector(reason) == SafeAllowanceGuard.DailyCapExceeded.selector, "daily cap error");

        _check(_approve(ALLOWED, 50));
        _after(true);
        require(guard.spentToday() == 150, "daily total");
    }

    function testNonSafeCallerRejected() public {
        try guard.checkTransaction(
            TOKEN, 0, _approve(ALLOWED, 10), SafeOperation.Call, 0, 0, 0, address(0), payable(address(0)), "", address(this)
        ) {
            revert("expected NotSafe");
        } catch (bytes memory reason) {
            require(_selector(reason) == SafeAllowanceGuard.NotSafe.selector, "not safe error");
        }

        try guard.checkAfterExecution(bytes32(uint256(1)), true) {
            revert("expected NotSafe after");
        } catch (bytes memory reason) {
            require(_selector(reason) == SafeAllowanceGuard.NotSafe.selector, "not safe after error");
        }
    }

    function testTransferFromRecipientMustBeAllowlisted() public {
        bytes memory data = abi.encodeWithSignature("transferFrom(address,address,uint256)", SAFE, BLOCKED, 10);
        bytes memory reason = _checkExpectRevert(data);
        require(_selector(reason) == SafeAllowanceGuard.CounterpartyNotAllowed.selector, "recipient blocked");
    }

    function testUnsuccessfulExecutionReleasesReservation() public {
        _check(_approve(ALLOWED, 100));
        _after(false);
        _check(_approve(ALLOWED, 100));
        _after(true);
        require(guard.spentToday() == 100, "released then committed");
    }

    function testZeroApproveRevokeAllowed() public {
        _check(_approve(BLOCKED, 0));
        require(guard.spentToday() == 0, "revoke spends nothing");
    }

    function _approve(address spender, uint256 amount) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("approve(address,uint256)", spender, amount);
    }

    function _check(bytes memory data) internal {
        vm.prank(SAFE);
        guard.checkTransaction(TOKEN, 0, data, SafeOperation.Call, 0, 0, 0, address(0), payable(address(0)), "", address(this));
    }

    function _checkExpectRevert(bytes memory data) internal returns (bytes memory reason) {
        vm.prank(SAFE);
        try guard.checkTransaction(
            TOKEN, 0, data, SafeOperation.Call, 0, 0, 0, address(0), payable(address(0)), "", address(this)
        ) {
            revert("expected revert");
        } catch (bytes memory caught) {
            reason = caught;
        }
    }

    function _after(bool success) internal {
        vm.prank(SAFE);
        guard.checkAfterExecution(bytes32(uint256(1)), success);
    }

    function _selector(bytes memory reason) internal pure returns (bytes4 selector) {
        require(reason.length >= 4, "short revert");
        assembly {
            selector := mload(add(reason, 0x20))
        }
    }
}
