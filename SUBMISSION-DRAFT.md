# DoraHacks Submission Draft — Reactive Omni Buildathon

Track: **Set It and Forget It**

## Name

Allowance Guardian

## Tagline

A vault that cancels dangerous token approvals on its own, as soon as the
approval event lands on-chain.

## Description

Most approval drains start the same way: a user signs one unlimited
`approve` on a site that looks legit, and the tokens are gone. Allowance
Guardian keeps tokens in a vault on Base Sepolia and watches the vault's own
approvals. A Reactive Contract on Lasna subscribes to the token's Approval
events. If an approval goes above the owner's safe limit, the guardian
requests a callback and the vault sets the allowance back to 0. Spenders the
owner marked as trusted are left alone. There is no keeper, bot, or server in
the loop.

The check runs twice. The Lasna contract filters by owner and amount inside
`react()` first, so normal approvals cost nothing. The vault then reads the
live allowance and checks its own limit and trusted list before revoking.
That second check matters because a callback can arrive after the owner has
already changed the approval. The callback function only accepts calls from
the Reactive callback proxy, and only for this guardian contract.

Policy changes are covered too. The guardian also subscribes to the vault's
policy events: lowering the safe limit syncs the guardian's pre-filter, and
any policy change that can strand a live allowance triggers a revalidation
callback that re-checks every spender the vault has approved and revokes the
ones that no longer fit. Existing allowances cannot outlive the policy that
allowed them.

## Evidence

- Public repository: https://github.com/Waguri-7/allowance-guardian
- AllowanceGuardian (Reactive Lasna): `0x94091e3a6385c43F3f45618A028E8CF609Da97c4`
- GuardianVault (Base Sepolia): `0x7Bd981E77c34cBf2D6fad521385F0f623079af0C`
- MockUSDC (Base Sepolia): `0xB1b30C7f98091F1946AF5C0C3D8dfE5226F87B1e`
- Origin approval transaction: `0x27386067886962e5803847e85b6e039ed6c80aea17a3983d83d95db05b3ba50f`
- Reactive transaction: `0xff35fb31450a1cbbbd239311056c7e5e75a1653fbd80d2c47430b6dd533c4d0b`
- Callback transaction: `0xfed97484e7479e6e3e94bea85a429df601172012ca1d2616e6af2be5ce608244`
- Policy-change transaction (`setSafeLimit`): `0xcb721f56e66c23f982ba298ff8b18d9cd6ad933ddaffb1c64376eca82cfa6b49`
- Policy reactive transaction: `0xeaf6e262ab6dda3d962dc8cb0d68f91fcadcdadaf24f5fed7f7372eba61eef04`
- Policy callback transaction: `0x21f58a1ad7da5d79f2868dbeecb888b17050e311478b28890b5b317cc2a122ca`
- Demo video (< 3 min): https://raw.githubusercontent.com/Waguri-7/allowance-guardian/main/allowance-guardian-demo.mp4

## How to verify

1. Read `allowance(vault, attacker)` on the token: it is 0 after the loop.
2. Open the reactive transaction on the Lasna explorer: `ApprovalSeen` and
   `RevokeRequested` are emitted by the guardian.
3. Open the callback transaction on Base Sepolia: it is delivered through the
   Reactive callback proxy and the vault emits `ApprovalRevoked`.
4. Open the policy callback transaction: the vault emits `PolicyRevalidated`
   after the safe-limit change, with no new approval in between.
5. Run `forge test` in the repository: eleven tests cover the loops, the
   policy exemptions and revalidation, and forged callers.
