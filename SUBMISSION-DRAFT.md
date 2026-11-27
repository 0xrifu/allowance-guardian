# DoraHacks Submission Draft — Reactive Omni Buildathon

Track: **Set It and Forget It**

## Name

Allowance Guardian

## Tagline

A vault that revokes dangerous ERC-20 approvals by itself, triggered by the
approval event on-chain.

## Description

Approval drains are one of the most common wallet thefts: one unlimited
`approve` on a look-alike site and the funds are gone. Allowance Guardian is a
self-custody vault whose approvals are policed by a Reactive Contract, with no
keeper, bot, or server anywhere in the loop. The vault on Base Sepolia holds
the tokens, so it polices only its own approvals. The rule is concrete: an
approval above the owner's configured safe limit is revoked; a spender the
owner explicitly trusts is exempt. When the vault grants an approval above
that limit, the Reactive Contract on Lasna requests a cross-chain callback,
and the vault, the final authority, revokes the allowance to 0 within callback
latency.

The reactive contract filters approvals by owner and amount inside `react()`
and drives the cross-chain callback. Policy is enforced twice on purpose: the
Lasna contract pre-filters so harmless approvals cost nothing, and the vault
independently re-checks the live allowance, the safe limit, and its
trusted-spender list before revoking, so a stale callback can never cancel an
approval the owner authorized. The callback entry point accepts calls only
from the Reactive callback proxy and only for the authorized reactive
contract.

## Evidence

- Public repository: <repo URL>
- AllowanceGuardian (Reactive Lasna): `0xB1b30C7f98091F1946AF5C0C3D8dfE5226F87B1e`
- GuardianVault (Base Sepolia): `0x6977dFB103d98b49eb9c399F14044043608DC95D`
- MockUSDC (Base Sepolia): `0xB1b30C7f98091F1946AF5C0C3D8dfE5226F87B1e`
- Origin approval transaction: `0xb129246c19cf2b21395ec67e8604e7efbbf07e7cf27851dba1a0396eedc55fe3`
- Reactive transaction: `0x9423a0826fdb7ea02832b1f60ccd0560584375627ed2d94a1ae6660c8e9f4ecb`
- Callback transaction: `0x7f650aacdfccb418cf6e38c9339748bfd4a7f25d528ef3264644313b7223a229`
- Demo video (< 3 min): <URL>

## How to verify

1. Read `allowance(vault, attacker)` on the token: it is 0 after the loop.
2. Open the reactive transaction on the Lasna explorer: `ApprovalSeen` and
   `RevokeRequested` are emitted by the guardian.
3. `getCallbacks(reactiveTxHash)` on the system contract returns the callback
   record with an empty error field and the destination transaction hash.
4. Run `forge test` in the repository: eight tests cover the loop, the policy
   exemptions, and forged callers.
