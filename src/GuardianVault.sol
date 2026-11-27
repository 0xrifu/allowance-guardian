// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { AbstractCallback } from "@reactive/src/base/AbstractCallback.sol";

interface IERC20 {
    function approve(address spender, uint256 amount) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

/// @title GuardianVault
/// @notice A self-custody vault whose ERC-20 approvals are policed by a Reactive Contract.
/// @dev Lives on the destination chain (Base Sepolia). The owner approves spenders through
///      `approveSpender`, exactly like approving a dApp from a normal wallet. If an approval
///      breaks policy, the Reactive Contract on Lasna calls back into `onApproval`, which
///      revokes it before a drainer can use it. The vault re-checks policy itself, so a
///      callback can never revoke a trusted spender or a within-limit approval.
contract GuardianVault is AbstractCallback {
    /// @notice Why a callback left an approval untouched.
    enum IgnoreReason {
        AlreadyZero,
        TrustedSpender,
        WithinSafeLimit
    }

    address public immutable owner;
    IERC20 public immutable token;

    /// @notice Approvals at or below this amount are considered safe and never revoked.
    uint256 public safeLimit;

    /// @notice Spenders the owner explicitly trusts, exempt from revocation.
    mapping(address => bool) public trusted;

    uint256 public totalRevokes;
    address public lastRevokedSpender;
    uint256 public lastRevokedAmount;

    event Deposited(address indexed from, uint256 amount);
    event Withdrawn(address indexed to, uint256 amount);
    event SpenderApproved(address indexed spender, uint256 amount);
    event TrustedSet(address indexed spender, bool trusted);
    event SafeLimitSet(uint256 safeLimit);
    event ApprovalRevoked(address indexed spender, uint256 revokedAmount);
    event ApprovalIgnored(address indexed spender, uint256 amount, IgnoreReason reason);

    error NotOwner(address caller);

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner(msg.sender);
        _;
    }

    /// @param callbackProxy_ Callback proxy on this chain (Base Sepolia).
    /// @param reactive_ The AllowanceGuardian reactive contract authorized to call back.
    /// @param token_ ERC-20 held by the vault.
    /// @param safeLimit_ Initial safe approval limit.
    constructor(IPayable callbackProxy_, address reactive_, address token_, uint256 safeLimit_)
        payable
        AbstractCallback(callbackProxy_, reactive_)
    {
        owner = msg.sender;
        token = IERC20(token_);
        safeLimit = safeLimit_;
    }

    /// @notice Moves tokens from the owner into the vault.
    function deposit(uint256 amount) external onlyOwner {
        token.transferFrom(msg.sender, address(this), amount);
        emit Deposited(msg.sender, amount);
    }

    /// @notice Withdraws tokens back to the owner.
    function withdraw(uint256 amount) external onlyOwner {
        token.transfer(msg.sender, amount);
        emit Withdrawn(msg.sender, amount);
    }

    /// @notice Approves a spender, mirroring a normal wallet approval to a dApp.
    /// @dev This is the action the guardian watches. Dangerous approvals made here are
    ///      revoked automatically by the reactive loop.
    function approveSpender(address spender, uint256 amount) external onlyOwner {
        token.approve(spender, amount);
        emit SpenderApproved(spender, amount);
    }

    function setTrusted(address spender, bool trusted_) external onlyOwner {
        trusted[spender] = trusted_;
        emit TrustedSet(spender, trusted_);
    }

    function setSafeLimit(uint256 safeLimit_) external onlyOwner {
        safeLimit = safeLimit_;
        emit SafeLimitSet(safeLimit_);
    }

    /// @notice Callback entry point invoked through the Reactive callback proxy.
    /// @dev `reactive_` is injected by the proxy and must be the authorized reactive
    ///      contract. The vault re-reads the live allowance and applies its own policy,
    ///      so the reactive side can only ever trigger revocations the owner opted into.
    function onApproval(address reactive_, address spender_, uint256 amount_)
        external
        onlyServiceProvider
        onlyCallbackSender(reactive_)
    {
        uint256 current = token.allowance(address(this), spender_);
        if (current == 0) {
            emit ApprovalIgnored(spender_, amount_, IgnoreReason.AlreadyZero);
            return;
        }
        if (trusted[spender_]) {
            emit ApprovalIgnored(spender_, current, IgnoreReason.TrustedSpender);
            return;
        }
        if (current <= safeLimit) {
            emit ApprovalIgnored(spender_, current, IgnoreReason.WithinSafeLimit);
            return;
        }
        token.approve(spender_, 0);
        totalRevokes++;
        lastRevokedSpender = spender_;
        lastRevokedAmount = current;
        emit ApprovalRevoked(spender_, current);
    }

    /// @notice Settles outstanding callback debt from the vault's own balance.
    function coverDebt() external {
        _coverDebt();
    }
}
