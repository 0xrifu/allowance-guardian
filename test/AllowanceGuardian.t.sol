// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test } from "forge-std/Test.sol";
import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { MockUSDC } from "../src/MockUSDC.sol";
import { GuardianVault } from "../src/GuardianVault.sol";
import { AllowanceGuardian } from "../src/AllowanceGuardian.sol";

/// @notice Stand-in for the Reactive system contract, etched at the canonical address.
contract MockSystemContract {
    struct Subscription {
        uint256 chainId;
        address contractAddress;
        uint256 topic0;
        uint256 topic1;
        uint256 topic2;
        uint256 topic3;
    }

    struct CallbackRequest {
        uint256 chainId;
        address recipient;
        uint64 gasLimit;
        bytes payload;
    }

    Subscription[] public subscriptions;
    CallbackRequest[] public callbacks;

    function subscribe(uint256 chainId_, address contract_, uint256 t0, uint256 t1, uint256 t2, uint256 t3) external {
        subscriptions.push(Subscription(chainId_, contract_, t0, t1, t2, t3));
    }

    function unsubscribe(uint256, address, uint256, uint256, uint256, uint256) external {}

    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 memory config_) external {
        callbacks.push(CallbackRequest(config_.chainId, config_.recipient, config_.gasLimit, config_.payload));
    }

    function requestCallback(ISystemContract.CallbackVersion, bytes memory) external {}

    function debt(address) external pure returns (uint256) {
        return 0;
    }

    function depositTo(address) external payable {}

    function subscriptionsCount() external view returns (uint256) {
        return subscriptions.length;
    }

    function callbacksCount() external view returns (uint256) {
        return callbacks.length;
    }
}

/// @notice Stand-in for the destination-chain callback proxy.
contract MockCallbackProxy {
    function debt(address) external pure returns (uint256) {
        return 0;
    }

    function depositTo(address) external payable {}

    receive() external payable {}
}

contract AllowanceGuardianTest is Test {
    address internal constant SYSTEM_ADDR = 0x8888888888888888888888888888888888888888;
    uint256 internal constant SAFE_LIMIT = 100e6; // 100 mUSDC

    MockSystemContract internal system;
    MockCallbackProxy internal proxy;
    MockUSDC internal token;
    AllowanceGuardian internal guardian;
    GuardianVault internal vault;

    address internal owner = address(this);
    address internal evil = address(0xE711);
    address internal other = address(0xB0B);

    function setUp() public {
        MockSystemContract mock = new MockSystemContract();
        vm.etch(SYSTEM_ADDR, address(mock).code);
        system = MockSystemContract(SYSTEM_ADDR);

        proxy = new MockCallbackProxy();
        token = new MockUSDC();

        guardian = new AllowanceGuardian(address(token), SAFE_LIMIT);
        vault = new GuardianVault(IPayable(payable(address(proxy))), address(guardian), address(token), SAFE_LIMIT);
        guardian.setVault(address(vault));

        token.mint(owner, 1_000_000e6);
        token.approve(address(vault), 1_000_000e6);
        vault.deposit(1_000_000e6);
    }

    function _approvalLog(address owner_, address spender_, uint256 amount_)
        internal
        view
        returns (IReactive.LogRecord memory)
    {
        return IReactive.LogRecord({
            chainId: 84532,
            contractAddress: address(token),
            topic0: uint256(keccak256("Approval(address,address,uint256)")),
            topic1: uint256(uint160(owner_)),
            topic2: uint256(uint160(spender_)),
            topic3: 0,
            data: abi.encode(amount_),
            blockNumber: 123,
            opCode: 3,
            blockHash: 0,
            txHash: 0xABC,
            logIndex: 0
        });
    }

    function testApprovalTopicMatches() public view {
        assertEq(guardian.APPROVAL_TOPIC0(), uint256(keccak256("Approval(address,address,uint256)")));
    }

    function testSubscriptionRegistered() public view {
        assertEq(system.subscriptionsCount(), 3);
        (uint256 chainId, address contractAddress, uint256 topic0,,,) = system.subscriptions(0);
        assertEq(chainId, 84532);
        assertEq(contractAddress, address(token));
        assertEq(topic0, guardian.APPROVAL_TOPIC0());

        (, address policyContract, uint256 policyTopic0,,,) = system.subscriptions(1);
        assertEq(policyContract, address(vault));
        assertEq(policyTopic0, guardian.SAFE_LIMIT_SET_TOPIC0());

        (, address trustedContract, uint256 trustedTopic0,,,) = system.subscriptions(2);
        assertEq(trustedContract, address(vault));
        assertEq(trustedTopic0, guardian.TRUSTED_SET_TOPIC0());
    }

    function testDangerousApprovalTriggersCallbackAndRevoke() public {
        vault.approveSpender(evil, type(uint256).max);
        assertEq(token.allowance(address(vault), evil), type(uint256).max);

        vm.prank(SYSTEM_ADDR);
        guardian.react(_approvalLog(address(vault), evil, type(uint256).max));

        assertEq(system.callbacksCount(), 1);
        (uint256 chainId, address recipient,, bytes memory payload) = system.callbacks(0);
        assertEq(chainId, 84532);
        assertEq(recipient, address(vault));

        // Simulate proxy delivery: first payload argument is overwritten with the guardian's address.
        (address injected, address spender, uint256 amount) = _decodePayload(payload);
        assertEq(injected, address(0));
        assertEq(spender, evil);
        assertEq(amount, type(uint256).max);

        vm.prank(address(proxy));
        vault.onApproval(address(guardian), spender, amount);

        assertEq(token.allowance(address(vault), evil), 0);
        assertEq(vault.totalRevokes(), 1);
        assertEq(vault.lastRevokedSpender(), evil);
    }

    function testSmallApprovalIgnored() public {
        vault.approveSpender(evil, 10e6);

        vm.prank(SYSTEM_ADDR);
        guardian.react(_approvalLog(address(vault), evil, 10e6));

        assertEq(system.callbacksCount(), 0);
        assertEq(token.allowance(address(vault), evil), 10e6);
    }

    function testTrustedSpenderNotRevoked() public {
        vault.setTrusted(evil, true);
        vault.approveSpender(evil, type(uint256).max);

        vm.prank(SYSTEM_ADDR);
        guardian.react(_approvalLog(address(vault), evil, type(uint256).max));
        assertEq(system.callbacksCount(), 1);

        vm.prank(address(proxy));
        vault.onApproval(address(guardian), evil, type(uint256).max);

        assertEq(token.allowance(address(vault), evil), type(uint256).max);
        assertEq(vault.totalRevokes(), 0);
    }

    function testOtherOwnerApprovalIgnored() public {
        vm.prank(SYSTEM_ADDR);
        guardian.react(_approvalLog(other, evil, type(uint256).max));
        assertEq(system.callbacksCount(), 0);
        assertEq(guardian.approvalsSeen(), 0);
    }

    function testLoweringLimitRevalidatesExistingApproval() public {
        vault.approveSpender(evil, 50e6);
        assertEq(vault.trackedSpendersCount(), 1);

        vm.prank(SYSTEM_ADDR);
        guardian.react(_approvalLog(address(vault), evil, 50e6));
        assertEq(system.callbacksCount(), 0);

        vault.setSafeLimit(10e6);

        vm.prank(SYSTEM_ADDR);
        guardian.react(_safeLimitLog(10e6));
        assertEq(guardian.safeLimit(), 10e6);
        assertEq(guardian.revalidationsRequested(), 1);
        assertEq(system.callbacksCount(), 1);

        vm.prank(address(proxy));
        uint256 revoked = vault.onPolicyChanged(address(guardian));
        assertEq(revoked, 1);
        assertEq(token.allowance(address(vault), evil), 0);
    }

    function testUntrustingRevalidatesExistingApproval() public {
        vault.setTrusted(evil, true);
        vault.approveSpender(evil, type(uint256).max);

        vm.prank(SYSTEM_ADDR);
        guardian.react(_approvalLog(address(vault), evil, type(uint256).max));
        assertEq(system.callbacksCount(), 1);

        vm.prank(address(proxy));
        vault.onApproval(address(guardian), evil, type(uint256).max);
        assertEq(token.allowance(address(vault), evil), type(uint256).max);

        vault.setTrusted(evil, false);

        vm.prank(SYSTEM_ADDR);
        guardian.react(_trustedLog(evil, false));
        assertEq(guardian.revalidationsRequested(), 1);
        assertEq(system.callbacksCount(), 2);

        vm.prank(address(proxy));
        uint256 revoked = vault.onPolicyChanged(address(guardian));
        assertEq(revoked, 1);
        assertEq(token.allowance(address(vault), evil), 0);
    }

    function testForgedPolicyCallbackReverts() public {
        vault.approveSpender(evil, type(uint256).max);

        vm.expectRevert();
        vault.onPolicyChanged(address(guardian));

        vm.prank(address(proxy));
        vm.expectRevert();
        vault.onPolicyChanged(other);

        assertEq(token.allowance(address(vault), evil), type(uint256).max);
    }

    function testForgedReactReverts() public {
        vm.expectRevert();
        guardian.react(_approvalLog(address(vault), evil, type(uint256).max));
    }

    function testForgedCallbackReverts() public {
        vault.approveSpender(evil, type(uint256).max);

        // Direct call not through the proxy.
        vm.expectRevert();
        vault.onApproval(address(guardian), evil, type(uint256).max);

        // Through the proxy but with the wrong reactive sender injected.
        vm.prank(address(proxy));
        vm.expectRevert();
        vault.onApproval(other, evil, type(uint256).max);

        assertEq(token.allowance(address(vault), evil), type(uint256).max);
    }

    function _safeLimitLog(uint256 safeLimit_) internal view returns (IReactive.LogRecord memory) {
        return IReactive.LogRecord({
            chainId: 84532,
            contractAddress: address(vault),
            topic0: uint256(keccak256("SafeLimitSet(uint256)")),
            topic1: 0,
            topic2: 0,
            topic3: 0,
            data: abi.encode(safeLimit_),
            blockNumber: 124,
            opCode: 1,
            blockHash: 0,
            txHash: 0xDEF,
            logIndex: 0
        });
    }

    function _trustedLog(address spender_, bool trusted_) internal view returns (IReactive.LogRecord memory) {
        return IReactive.LogRecord({
            chainId: 84532,
            contractAddress: address(vault),
            topic0: uint256(keccak256("TrustedSet(address,bool)")),
            topic1: uint256(uint160(spender_)),
            topic2: 0,
            topic3: 0,
            data: abi.encode(trusted_),
            blockNumber: 125,
            opCode: 2,
            blockHash: 0,
            txHash: 0xF00D,
            logIndex: 0
        });
    }

    function _decodePayload(bytes memory payload)
        internal
        pure
        returns (address injected, address spender, uint256 amount)
    {
        // Skip the 4-byte selector, then decode the three arguments.
        bytes memory args = new bytes(payload.length - 4);
        for (uint256 i = 0; i < args.length; i++) {
            args[i] = payload[i + 4];
        }
        return abi.decode(args, (address, address, uint256));
    }
}
