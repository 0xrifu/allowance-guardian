// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { AbstractReactive } from "@reactive/src/base/AbstractReactive.sol";

/// @title AllowanceGuardian
/// @notice Reactive Contract that watches a GuardianVault's ERC-20 approvals and revokes dangerous ones.
/// @dev Deployed on Reactive Lasna. Subscribes to `Approval` events of the vault's token on
///      Base Sepolia. When the vault grants an approval above the safe limit, `react()` requests
///      a callback to the vault, which re-checks policy and revokes. It also subscribes to the
///      vault's policy events: a safe-limit change syncs this contract's pre-filter, and any
///      policy change requests a revalidation callback so existing allowances are re-checked.
///      The loop needs no keeper, bot, or server: the events themselves are the triggers.
contract AllowanceGuardian is AbstractReactive {
    uint256 public constant ORIGIN_CHAIN_ID = 84532; // Base Sepolia
    uint64 public constant CALLBACK_GAS_LIMIT = 1_000_000;

    /// @notice keccak256("Approval(address,address,uint256)")
    uint256 public constant APPROVAL_TOPIC0 =
        0x8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925;

    /// @notice keccak256("SafeLimitSet(uint256)")
    uint256 public constant SAFE_LIMIT_SET_TOPIC0 =
        0xa572e5fce043c9368c56665239ef37945ce61ca8dbfdcfec0db3e677406af304;

    /// @notice keccak256("TrustedSet(address,bool)")
    uint256 public constant TRUSTED_SET_TOPIC0 =
        0x019f9731b11c764801efc18771c11821f3879118f718a4c05ba2a6d40df63784;

    /// @notice keccak256("TokenSafeLimitSet(address,uint256)")
    uint256 public constant TOKEN_SAFE_LIMIT_SET_TOPIC0 =
        0x6fbb82af5a46f1a1c525d3304ea460dabfd84542b2cd9eca064ccdd9592d9895;

    address public immutable owner;
    address public immutable token;

    /// @notice Approvals above this amount trigger a revoke callback. Mirrors the vault's limit
    ///         and is re-synced from the vault's `SafeLimitSet` events.
    uint256 public safeLimit;

    /// @notice Tokens whose Approval events are watched (primary plus added tokens).
    mapping(address => bool) public watchedToken;

    /// @notice Per-token pre-filter limit; the vault always makes the final decision.
    mapping(address => uint256) public tokenSafeLimit;

    /// @notice The GuardianVault on Base Sepolia: watched owner and callback recipient.
    address public vault;

    uint256 public approvalsSeen;
    uint256 public revokesRequested;
    uint256 public policyChangesSeen;
    uint256 public revalidationsRequested;

    event VaultSet(address indexed vault);
    event TokenAdded(address indexed token, uint256 safeLimit);
    event ApprovalSeen(address indexed spender, uint256 amount, uint256 originTxHash);
    event RevokeRequested(address indexed spender, uint256 amount);
    event SafeLimitSynced(uint256 safeLimit);
    event TrustedSeen(address indexed spender, bool trusted);
    event RevalidationRequested();

    error NotOwner(address caller);

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner(msg.sender);
        _;
    }

    /// @param token_ ERC-20 on Base Sepolia whose Approval events are watched.
    /// @param safeLimit_ Approvals above this amount trigger a revoke callback.
    /// @dev Payable so the contract can be funded with lREACT at deployment; reactive
    ///      transactions are billed to this contract, so it must hold a balance before
    ///      the first event arrives.
    constructor(address token_, uint256 safeLimit_) payable {
        owner = msg.sender;
        token = token_;
        safeLimit = safeLimit_;
        watchedToken[token_] = true;
        tokenSafeLimit[token_] = safeLimit_;
        SYSTEM.subscribe(
            ORIGIN_CHAIN_ID,
            token_,
            APPROVAL_TOPIC0,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
    }

    /// @notice Adds another token to the pre-filter watch list.
    function addToken(address token_, uint256 safeLimit_) external onlyOwner {
        watchedToken[token_] = true;
        tokenSafeLimit[token_] = safeLimit_;
        SYSTEM.subscribe(
            ORIGIN_CHAIN_ID,
            token_,
            APPROVAL_TOPIC0,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
        emit TokenAdded(token_, safeLimit_);
    }

    /// @notice Points the guardian at its vault. Called once after the vault is deployed.
    /// @dev Also subscribes to the vault's policy events so limit changes sync the pre-filter
    ///      and policy changes trigger revalidation of existing allowances.
    function setVault(address vault_) external onlyOwner {
        vault = vault_;
        SYSTEM.subscribe(
            ORIGIN_CHAIN_ID,
            vault_,
            SAFE_LIMIT_SET_TOPIC0,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
        SYSTEM.subscribe(
            ORIGIN_CHAIN_ID,
            vault_,
            TRUSTED_SET_TOPIC0,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
        SYSTEM.subscribe(
            ORIGIN_CHAIN_ID,
            vault_,
            TOKEN_SAFE_LIMIT_SET_TOPIC0,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
        emit VaultSet(vault_);
    }

    /// @inheritdoc IReactive
    function react(LogRecord calldata log_) external onlySystem {
        if (vault == address(0)) return;
        if (log_.chainId != ORIGIN_CHAIN_ID) return;

        if (log_.contractAddress == vault) {
            _reactToPolicyEvent(log_);
            return;
        }

        // opCode is the log's topic count: Approval carries topic0 plus two indexed fields.
        if (log_.opCode != 3) return;
        if (!watchedToken[log_.contractAddress]) return;
        if (log_.topic0 != APPROVAL_TOPIC0) return;
        // topic1 is the indexed `owner` of the Approval event; only the vault's approvals matter.
        if (log_.topic1 != uint256(uint160(vault))) return;

        address spender = address(uint160(log_.topic2));
        uint256 amount = abi.decode(log_.data, (uint256));

        approvalsSeen++;
        emit ApprovalSeen(spender, amount, log_.txHash);

        if (amount <= tokenSafeLimit[log_.contractAddress]) return;

        bytes memory payload = log_.contractAddress == token
            ? abi.encodeWithSignature("onApproval(address,address,uint256)", address(0), spender, amount)
            : abi.encodeWithSignature(
                "onApprovalForToken(address,address,address,uint256)",
                address(0),
                log_.contractAddress,
                spender,
                amount
            );

        SYSTEM.requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0({
            chainId: ORIGIN_CHAIN_ID,
            recipient: vault,
            gasLimit: CALLBACK_GAS_LIMIT,
            payload: payload
        }));

        revokesRequested++;
        emit RevokeRequested(spender, amount);
    }

    function _reactToPolicyEvent(LogRecord calldata log_) internal {
        // SafeLimitSet has no indexed fields (opCode 1); TrustedSet has one (opCode 2).
        if (log_.topic0 == SAFE_LIMIT_SET_TOPIC0 && log_.opCode == 1) {
            safeLimit = abi.decode(log_.data, (uint256));
            tokenSafeLimit[token] = safeLimit;
            policyChangesSeen++;
            emit SafeLimitSynced(safeLimit);
            _requestRevalidation();
        } else if (log_.topic0 == TOKEN_SAFE_LIMIT_SET_TOPIC0 && log_.opCode == 2) {
            address token_ = address(uint160(log_.topic1));
            tokenSafeLimit[token_] = abi.decode(log_.data, (uint256));
            policyChangesSeen++;
            emit SafeLimitSynced(tokenSafeLimit[token_]);
            _requestRevalidation();
        } else if (log_.topic0 == TRUSTED_SET_TOPIC0 && log_.opCode == 2) {
            address spender = address(uint160(log_.topic1));
            bool trusted = abi.decode(log_.data, (bool));
            policyChangesSeen++;
            emit TrustedSeen(spender, trusted);
            // Trusting a spender can only relax policy; untrusting may strand a live allowance.
            if (!trusted) _requestRevalidation();
        }
    }

    function _requestRevalidation() internal {
        bytes memory payload = abi.encodeWithSignature("onPolicyChanged(address)", address(0));

        SYSTEM.requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0({
            chainId: ORIGIN_CHAIN_ID,
            recipient: vault,
            gasLimit: CALLBACK_GAS_LIMIT,
            payload: payload
        }));

        revalidationsRequested++;
        emit RevalidationRequested();
    }

    /// @notice Settles outstanding reactive-transaction debt from this contract's own balance.
    function coverDebt() external {
        _coverDebt();
    }
}
