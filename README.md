# Allowance Guardian

A self-custody vault whose ERC-20 approvals are policed by a Reactive Contract.
The rule is concrete: an approval above the owner's configured safe limit is
revoked; a spender the owner explicitly trusts is exempt. When the vault
grants a dangerous approval, the approval event itself triggers an automatic
on-chain revoke within callback latency. No keeper, bot, or server is involved.

Built for the **Reactive Omni Buildathon** (Set It and Forget It track).

## The problem

Approval drains are one of the most common wallet thefts: a user signs one
`approve(spender, MAX)` on a look-alike site and the funds are gone. Wallets warn,
but nothing acts. Allowance Guardian acts: the moment a risky approval lands
on-chain, it is revoked by a callback that the approval event itself triggered.

## How it works

```
Base Sepolia                          Reactive Lasna
────────────                          ──────────────
GuardianVault.approveSpender()
        │
        ▼
MockUSDC emits Approval ───────────►  AllowanceGuardian.react()
(vault, spender, amount)              checks policy pre-filter
                                              │
                                              ▼
                                      SYSTEM.requestCallbackV_1_0()
                                              │
        ┌─────────────────────────────────────┘
        ▼
Callback proxy ──► GuardianVault.onApproval()
                   re-checks policy, revokes to 0
```

1. `AllowanceGuardian` (Lasna) subscribes to `Approval` events of the vault's
   token on Base Sepolia (chain 84532).
2. `react()` filters for approvals where the owner is the vault and the amount
   exceeds the safe limit, then requests a callback.
3. The callback proxy delivers `onApproval` to `GuardianVault`, which verifies
   both the proxy and the reactive sender, re-reads the live allowance, and
   revokes it unless the spender is trusted or within the safe limit.

Policy lives in two places on purpose: the reactive contract pre-filters so
harmless approvals cost nothing, and the vault makes the final decision, so a
callback can never revoke an approval the owner opted into.

## Contracts

| Contract | Chain | Role |
| --- | --- | --- |
| `AllowanceGuardian` | Reactive Lasna (5318007) | Subscribes to approvals, requests revoke callbacks |
| `GuardianVault` | Base Sepolia (84532) | Holds tokens, approves spenders, revokes on callback |
| `MockUSDC` | Base Sepolia (84532) | Demo ERC-20 (6 decimals) |

## Deployment order

The vault needs the reactive contract's address at construction, and the
reactive contract needs the vault's address before it can name a callback
recipient, so deployment breaks the cycle on the reactive side:

1. `script/DeployToken.s.sol` on Base Sepolia: deploy `MockUSDC`.
2. `script/DeployGuardian.s.sol` on Lasna: deploy `AllowanceGuardian` funded
   with lREACT (`TOKEN`, `FUNDING_WEI` env vars).
3. `script/DeployVault.s.sol` on Base Sepolia: deploy `GuardianVault` with the
   Base Sepolia callback proxy (`0x476F44b11F5C942c58f4c8E3d0300E5710743585`)
   and the guardian's address; mint, deposit, and credit callback reserves
   through the proxy (`TOKEN`, `GUARDIAN`, `VAULT_FUNDING_WEI`, `RESERVE_WEI`).
4. On Lasna: `AllowanceGuardian.setVault(vault)`.

Funding matters on both sides: the reactive contract pays for reactive
transactions in lREACT, and the vault pays for callbacks in Base Sepolia ETH.
A contract in debt receives nothing.

## Demo loop

1. `GuardianVault.approveSpender(attacker, type(uint256).max)` on Base Sepolia.
2. The `Approval` event reaches Lasna; `react()` requests the callback.
3. The callback lands on Base Sepolia and the allowance reads `0`.

Submission evidence is the three transaction hashes of that loop: the origin
approval, the reactive transaction, and the callback.

## Limitations

Revocation is reactive, not preventive: a spender could use an excessive
allowance inside the callback latency window, so the guardian narrows the
exposure window rather than eliminating it. The guardian's safe limit is a
pre-filter fixed at deployment while the vault's limit is owner-mutable; the
vault is authoritative, and lowering the vault limit below the guardian's
would leave approvals between the two values without callbacks. Policy
changes also do not revalidate existing allowances, since lowering the limit
or untrusting a spender emits no new `Approval` event. A production version
would track spenders and revalidate them on policy changes.

## Tests

```
forge test
```

Eight tests cover the subscription, the full revoke loop, the safe-limit and
trusted-spender exemptions, foreign-owner filtering, and forged `react()` /
callback callers.
