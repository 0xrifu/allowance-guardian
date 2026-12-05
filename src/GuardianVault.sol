// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { AbstractCallback } from "@reactive/src/base/AbstractCallback.sol";
import { IERC20 } from "./IERC20.sol";
import { SafeERC20 } from "./SafeERC20.sol";

/// @title GuardianVault
/// @notice A self-custody vault whose ERC-20 approvals are policed by a Reactive Contract.
/// @dev Lives on the destination chain (Base Sepolia). The owner approves spenders through
///      `approveSpender`, exactly like approving a dApp from a normal wallet. If an approval
///      breaks policy, the Reactive Contract on Lasna calls back into `onApproval`, which
///      revokes it before a drainer can use it. The vault re-checks policy itself, so a
///      callback can never revoke a trusted spender or a within-limit approval.
///      Multi-token: the constructor token is the primary token (backward-compatible
///      entry points target it); additional tokens get per-token safe limits, trusted
///      lists, per-spender caps/expiries, and per-token spender tracking.
contract GuardianVault is AbstractCallback {
    using SafeERC20 for IERC20;

    /// @notice Why a callback left an approval untouched.
    enum IgnoreReason {
        AlreadyZero,
        TrustedSpender,
        WithinSafeLimit
    }

    /// @notice Optional per-spender policy override for one token.
    struct SpenderPolicy {
        bool hasCap;
        uint256 cap;
        uint64 expiry; // 0 = no expiry; approval is revoked once block.timestamp > expiry
    }

    uint256 public constant MAX_REVALIDATION_PAGE = 50;

    address public owner;
    address public pendingOwner;

    /// @notice Primary token from construction; legacy entry points target it.
    IERC20 public immutable token;

    /// @notice Approvals at or below this amount are considered safe for the primary token.
    uint256 public safeLimit;

    /// @notice Per-token safe-limit override; unset tokens fall back to `safeLimit`.
    mapping(address => uint256) public tokenSafeLimit;
    mapping(address => bool) public tokenSafeLimitSet;

    /// @notice Spenders the owner explicitly trusts on the primary token, exempt from revocation.
    mapping(address => bool) public trusted;

    /// @notice Trusted spenders for non-primary tokens.
    mapping(address => mapping(address => bool)) public tokenTrusted;

    /// @notice Optional per-spender cap/expiry per token.
    mapping(address => mapping(address => SpenderPolicy)) public spenderPolicies;

    /// @notice Every spender the vault has approved on the primary token, kept for revalidation.
    address[] public trackedSpenders;

    /// @notice Tracked spenders for non-primary tokens.
    mapping(address => address[]) internal _trackedByToken;

    /// @notice Whether a spender is already tracked for a token.
    mapping(address => mapping(address => bool)) public isTrackedSpender;

    /// @notice Cursor for paged revalidation per token.
    mapping(address => uint256) public revalidationCursor;

    uint256 public totalRevokes;
    address public lastRevokedSpender;
    uint256 public lastRevokedAmount;

    event Deposited(address indexed from, uint256 amount);
    event Withdrawn(address indexed to, uint256 amount);
    event SpenderApproved(address indexed spender, uint256 amount);
    event TrustedSet(address indexed spender, bool trusted);
    event SafeLimitSet(uint256 safeLimit);
    event TokenSafeLimitSet(address indexed token, uint256 safeLimit);
    event TokenTrustedSet(address indexed token, address indexed spender, bool trusted);
    event SpenderPolicySet(address indexed token, address indexed spender, uint256 cap, uint64 expiry);
    event ApprovalRevoked(address indexed spender, uint256 revokedAmount);
    event ApprovalIgnored(address indexed spender, uint256 amount, IgnoreReason reason);
    event SpenderTracked(address indexed spender);
    event PolicyRevalidated(uint256 revokedCount);
    event OwnershipTransferStarted(address indexed currentOwner, address indexed pendingOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    error NotOwner(address caller);
    error NotPendingOwner(address caller);
    error ZeroAddress();

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner(msg.sender);
        _;
    }

    /// @param callbackProxy_ Callback proxy on this chain (Base Sepolia).
    /// @param reactive_ The AllowanceGuardian reactive contract authorized to call back.
    /// @param token_ Primary ERC-20 held by the vault.
    /// @param safeLimit_ Initial safe approval limit.
    constructor(IPayable callbackProxy_, address reactive_, address token_, uint256 safeLimit_)
        payable
        AbstractCallback(callbackProxy_, reactive_)
    {
        owner = msg.sender;
        token = IERC20(token_);
        safeLimit = safeLimit_;
    }

    // --- Ownership (two-step) ---

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ZeroAddress();
        pendingOwner = newOwner;
        emit OwnershipTransferStarted(owner, newOwner);
    }

    function acceptOwnership() external {
        if (msg.sender != pendingOwner) revert NotPendingOwner(msg.sender);
        address previous = owner;
        owner = msg.sender;
        pendingOwner = address(0);
        emit OwnershipTransferred(previous, msg.sender);
    }

    // --- Owner actions (primary token, backward compatible) ---

    /// @notice Moves primary tokens from the owner into the vault.
    function deposit(uint256 amount) external onlyOwner {
        _deposit(token, amount);
    }

    /// @notice Withdraws primary tokens back to the owner.
    function withdraw(uint256 amount) external onlyOwner {
        _withdraw(token, amount);
    }

    /// @notice Approves a spender on the primary token, mirroring a wallet approval.
    function approveSpender(address spender, uint256 amount) external onlyOwner {
        _approveSpender(token, spender, amount);
    }

    function setTrusted(address spender, bool trusted_) external onlyOwner {
        trusted[spender] = trusted_;
        emit TrustedSet(spender, trusted_);
    }

    function setSafeLimit(uint256 safeLimit_) external onlyOwner {
        safeLimit = safeLimit_;
        emit SafeLimitSet(safeLimit_);
    }

    // --- Owner actions (multi-token) ---

    function deposit(address token_, uint256 amount) external onlyOwner {
        _deposit(IERC20(token_), amount);
    }

    function withdraw(address token_, uint256 amount) external onlyOwner {
        _withdraw(IERC20(token_), amount);
    }

    function approveSpender(address token_, address spender, uint256 amount) external onlyOwner {
        _approveSpender(IERC20(token_), spender, amount);
    }

    function setTokenSafeLimit(address token_, uint256 safeLimit_) external onlyOwner {
        tokenSafeLimit[token_] = safeLimit_;
        tokenSafeLimitSet[token_] = true;
        emit TokenSafeLimitSet(token_, safeLimit_);
    }

    function setTrusted(address token_, address spender, bool trusted_) external onlyOwner {
        if (token_ == address(token)) {
            trusted[spender] = trusted_;
            emit TrustedSet(spender, trusted_);
        } else {
            tokenTrusted[token_][spender] = trusted_;
            emit TokenTrustedSet(token_, spender, trusted_);
        }
    }

    /// @notice Sets an optional per-spender cap and/or expiry for one token.
    /// @dev Pass `hasCap=false` to clear the cap; `expiry=0` clears the expiry.
    function setSpenderPolicy(address token_, address spender, bool hasCap, uint256 cap, uint64 expiry)
        external
        onlyOwner
    {
        spenderPolicies[token_][spender] = SpenderPolicy({hasCap: hasCap, cap: cap, expiry: expiry});
        _trackSpender(token_, spender);
        emit SpenderPolicySet(token_, spender, hasCap ? cap : 0, expiry);
    }

    // --- Views ---

    function effectiveSafeLimit(address token_, address spender) public view returns (uint256) {
        uint256 limit = tokenSafeLimitSet[token_] ? tokenSafeLimit[token_] : safeLimit;
        SpenderPolicy memory policy = spenderPolicies[token_][spender];
        if (policy.hasCap && policy.cap < limit) limit = policy.cap;
        return limit;
    }

    function isTrusted(address token_, address spender) public view returns (bool) {
        return token_ == address(token) ? trusted[spender] : tokenTrusted[token_][spender];
    }

    /// @notice Number of spenders tracked for policy revalidation on the primary token.
    function trackedSpendersCount() external view returns (uint256) {
        return trackedSpenders.length;
    }

    function trackedSpendersCount(address token_) external view returns (uint256) {
        return _trackedList(token_).length;
    }

    // --- Reactive callbacks ---

    /// @notice Callback entry point for primary-token approvals.
    function onApproval(address reactive_, address spender_, uint256 amount_)
        external
        onlyServiceProvider
        onlyCallbackSender(reactive_)
    {
        _onApproval(token, spender_, amount_);
    }

    /// @notice Callback entry point for approvals on any token.
    function onApprovalForToken(address reactive_, address token_, address spender_, uint256 amount_)
        external
        onlyServiceProvider
        onlyCallbackSender(reactive_)
    {
        _onApproval(IERC20(token_), spender_, amount_);
    }

    /// @notice Callback entry point for policy changes; revalidates one bounded page.
    function onPolicyChanged(address reactive_)
        external
        onlyServiceProvider
        onlyCallbackSender(reactive_)
        returns (uint256 revokedCount)
    {
        revokedCount = _revalidateNextPage(address(token));
        emit PolicyRevalidated(revokedCount);
    }

    /// @notice Paged revalidation callback for a specific token.
    function onPolicyChangedPaged(address reactive_, address token_, uint256 cursor_, uint256 pageSize_)
        external
        onlyServiceProvider
        onlyCallbackSender(reactive_)
        returns (uint256 nextCursor, uint256 revokedCount)
    {
        (nextCursor, revokedCount) = _revalidatePage(token_, cursor_, pageSize_);
        revalidationCursor[token_] = nextCursor;
        emit PolicyRevalidated(revokedCount);
    }

    /// @notice Owner-driven paged revalidation (also useful after manual policy edits).
    function revalidate(address token_, uint256 cursor_, uint256 pageSize_)
        external
        onlyOwner
        returns (uint256 nextCursor, uint256 revokedCount)
    {
        (nextCursor, revokedCount) = _revalidatePage(token_, cursor_, pageSize_);
        revalidationCursor[token_] = nextCursor;
        emit PolicyRevalidated(revokedCount);
    }

    // --- Internals ---

    function _deposit(IERC20 token_, uint256 amount) internal {
        token_.safeTransferFrom(msg.sender, address(this), amount);
        emit Deposited(msg.sender, amount);
    }

    function _withdraw(IERC20 token_, uint256 amount) internal {
        token_.safeTransfer(msg.sender, amount);
        emit Withdrawn(msg.sender, amount);
    }

    function _approveSpender(IERC20 token_, address spender, uint256 amount) internal {
        _trackSpender(address(token_), spender);
        token_.forceApprove(spender, amount);
        emit SpenderApproved(spender, amount);
    }

    function _onApproval(IERC20 token_, address spender_, uint256 amount_) internal {
        _trackSpender(address(token_), spender_);
        uint256 current = token_.allowance(address(this), spender_);
        if (current == 0) {
            emit ApprovalIgnored(spender_, amount_, IgnoreReason.AlreadyZero);
            return;
        }
        if (_isExpired(address(token_), spender_)) {
            _revoke(token_, spender_, current);
            return;
        }
        if (isTrusted(address(token_), spender_)) {
            emit ApprovalIgnored(spender_, current, IgnoreReason.TrustedSpender);
            return;
        }
        if (current <= effectiveSafeLimit(address(token_), spender_)) {
            emit ApprovalIgnored(spender_, current, IgnoreReason.WithinSafeLimit);
            return;
        }
        _revoke(token_, spender_, current);
    }

    function _isExpired(address token_, address spender) internal view returns (bool) {
        uint64 expiry = spenderPolicies[token_][spender].expiry;
        return expiry != 0 && block.timestamp > expiry;
    }

    function _trackedList(address token_) internal view returns (address[] storage) {
        if (token_ == address(token)) return trackedSpenders;
        return _trackedByToken[token_];
    }

    function _trackSpender(address token_, address spender) internal {
        if (spender == address(0) || isTrackedSpender[token_][spender]) return;
        isTrackedSpender[token_][spender] = true;
        _trackedList(token_).push(spender);
        emit SpenderTracked(spender);
    }

    function _revoke(IERC20 token_, address spender, uint256 current) internal {
        token_.forceApprove(spender, 0);
        totalRevokes++;
        lastRevokedSpender = spender;
        lastRevokedAmount = current;
        emit ApprovalRevoked(spender, current);
    }

    function _revalidateNextPage(address token_) internal returns (uint256 revokedCount) {
        (uint256 nextCursor, uint256 revoked) =
            _revalidatePage(token_, revalidationCursor[token_], MAX_REVALIDATION_PAGE);
        revalidationCursor[token_] = nextCursor;
        return revoked;
    }

    /// @dev Processes at most `pageSize` tracked spenders starting at `cursor`.
    ///      Spenders with zero allowance and no remaining policy are pruned (swap-pop),
    ///      so the tracked set cannot grow without bound.
    function _revalidatePage(address token_, uint256 cursor_, uint256 pageSize_)
        internal
        returns (uint256 nextCursor, uint256 revokedCount)
    {
        address[] storage list = _trackedList(token_);
        if (pageSize_ == 0 || pageSize_ > MAX_REVALIDATION_PAGE) pageSize_ = MAX_REVALIDATION_PAGE;
        uint256 i = cursor_ >= list.length ? 0 : cursor_;
        uint256 processed = 0;
        while (processed < pageSize_ && i < list.length) {
            address spender = list[i];
            uint256 current = IERC20(token_).allowance(address(this), spender);
            SpenderPolicy memory policy = spenderPolicies[token_][spender];
            bool prunable = current == 0 && !policy.hasCap && policy.expiry == 0 && !isTrusted(token_, spender);
            if (prunable) {
                list[i] = list[list.length - 1];
                list.pop();
                isTrackedSpender[token_][spender] = false;
                continue; // re-examine the swapped-in spender without consuming page budget
            }
            processed++;
            i++;
            if (current == 0) continue;
            if (_isExpired(token_, spender)) {
                _revoke(IERC20(token_), spender, current);
                revokedCount++;
            } else if (!isTrusted(token_, spender) && current > effectiveSafeLimit(token_, spender)) {
                _revoke(IERC20(token_), spender, current);
                revokedCount++;
            }
        }
        nextCursor = i >= list.length ? 0 : i;
    }

    /// @notice Settles outstanding callback debt from the vault's own balance.
    function coverDebt() external {
        _coverDebt();
    }
}
