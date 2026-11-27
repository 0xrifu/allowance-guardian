// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { AbstractReactive } from "@reactive/src/base/AbstractReactive.sol";

/// @title AllowanceGuardian
/// @notice Reactive Contract that watches a GuardianVault's ERC-20 approvals and revokes dangerous ones.
/// @dev Deployed on Reactive Lasna. Subscribes to `Approval` events of the vault's token on
///      Base Sepolia. When the vault grants an approval above the safe limit, `react()` requests
///      a callback to the vault, which re-checks policy and revokes. The loop needs no keeper,
///      bot, or server: the approval event itself is the trigger.
contract AllowanceGuardian is AbstractReactive {
    uint256 public constant ORIGIN_CHAIN_ID = 84532; // Base Sepolia
    uint64 public constant CALLBACK_GAS_LIMIT = 1_000_000;

    /// @notice keccak256("Approval(address,address,uint256)")
    uint256 public constant APPROVAL_TOPIC0 =
        0x8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925;

    address public immutable owner;
    address public immutable token;

    /// @notice Approvals above this amount trigger a revoke callback. Mirrors the vault's limit.
    uint256 public immutable safeLimit;

    /// @notice The GuardianVault on Base Sepolia: watched owner and callback recipient.
    address public vault;

    uint256 public approvalsSeen;
    uint256 public revokesRequested;

    event VaultSet(address indexed vault);
    event ApprovalSeen(address indexed spender, uint256 amount, uint256 originTxHash);
    event RevokeRequested(address indexed spender, uint256 amount);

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
        SYSTEM.subscribe(
            ORIGIN_CHAIN_ID,
            token_,
            APPROVAL_TOPIC0,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
    }

    /// @notice Points the guardian at its vault. Called once after the vault is deployed.
    function setVault(address vault_) external onlyOwner {
        vault = vault_;
        emit VaultSet(vault_);
    }

    /// @inheritdoc IReactive
    function react(LogRecord calldata log_) external onlySystem {
        if (vault == address(0)) return;
        if (log_.chainId != ORIGIN_CHAIN_ID) return;
        if (log_.contractAddress != token) return;
        if (log_.topic0 != APPROVAL_TOPIC0 || log_.opCode != 3) return;
        // topic1 is the indexed `owner` of the Approval event; only the vault's approvals matter.
        if (log_.topic1 != uint256(uint160(vault))) return;

        address spender = address(uint160(log_.topic2));
        uint256 amount = abi.decode(log_.data, (uint256));

        approvalsSeen++;
        emit ApprovalSeen(spender, amount, log_.txHash);

        if (amount <= safeLimit) return;

        bytes memory payload = abi.encodeWithSignature(
            "onApproval(address,address,uint256)",
            address(0),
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

    /// @notice Settles outstanding reactive-transaction debt from this contract's own balance.
    function coverDebt() external {
        _coverDebt();
    }
}
