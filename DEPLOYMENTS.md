# Allowance Guardian — Deployments

Deployer (throwaway testnet wallet): `0x3A59b37f98992B07A2e3E87cB262F128CA90DFa1`

## Current deployment (v2, policy revalidation)

| Contract | Chain | Address |
| --- | --- | --- |
| MockUSDC | Base Sepolia (84532) | `0xB1b30C7f98091F1946AF5C0C3D8dfE5226F87B1e` |
| AllowanceGuardian | Reactive Lasna (5318007) | `0x94091e3a6385c43F3f45618A028E8CF609Da97c4` |
| GuardianVault | Base Sepolia (84532) | `0x7Bd981E77c34cBf2D6fad521385F0f623079af0C` |

The guardian was pointed at the vault with `setVault` in Lasna transaction
`0x5da4df985ec73a8b0110768e92368f25e62abc3361913bfab8f43914425b71f5`, which
also registered the vault's `SafeLimitSet` and `TrustedSet` subscriptions.

### Approval revoke loop (verified 2026-11-28)

| Step | Chain | Hash |
| --- | --- | --- |
| Origin approval (vault approves attacker `0x1111…1111`, max) | Base Sepolia | `0x27386067886962e5803847e85b6e039ed6c80aea17a3983d83d95db05b3ba50f` |
| Reactive transaction (`ApprovalSeen`, `RevokeRequested`) | Reactive Lasna | `0xff35fb31450a1cbbbd239311056c7e5e75a1653fbd80d2c47430b6dd533c4d0b` |
| Callback (revoke, delivered through the callback proxy) | Base Sepolia | `0xfed97484e7479e6e3e94bea85a429df601172012ca1d2616e6af2be5ce608244` |

Final allowance after the loop: **0** (verified on-chain).

### Policy revalidation loop (verified 2026-11-28)

The vault approved spender `0x2222…2222` for 50 mUSDC, within the then-current
100 mUSDC safe limit. The owner then lowered the vault's safe limit to
10 mUSDC. No new `Approval` event fired for the stranded allowance; the
`SafeLimitSet` event alone drove the loop.

| Step | Chain | Hash |
| --- | --- | --- |
| Origin approval (50 mUSDC, within the old limit) | Base Sepolia | `0x14c91e8989c2f1f8bc4ab573be2894bcf8ef0919b8bfdfaaf9a9d6bc775a7a4a` |
| Policy change (`setSafeLimit(10 mUSDC)`) | Base Sepolia | `0xcb721f56e66c23f982ba298ff8b18d9cd6ad933ddaffb1c64376eca82cfa6b49` |
| Reactive transaction (`SafeLimitSynced`, `RevalidationRequested`) | Reactive Lasna | `0xeaf6e262ab6dda3d962dc8cb0d68f91fcadcdadaf24f5fed7f7372eba61eef04` |
| Callback (`PolicyRevalidated`, revoked count 1) | Base Sepolia | `0x21f58a1ad7da5d79f2868dbeecb888b17050e311478b28890b5b317cc2a122ca` |

Final allowance after the loop: **0**, and the guardian's synced safe limit
reads back as 10 mUSDC (both verified on-chain).

## Previous deployment (v1)

| Contract | Chain | Address |
| --- | --- | --- |
| AllowanceGuardian | Reactive Lasna (5318007) | `0xB1b30C7f98091F1946AF5C0C3D8dfE5226F87B1e` |
| GuardianVault | Base Sepolia (84532) | `0x6977dFB103d98b49eb9c399F14044043608DC95D` |

The v1 token and guardian share an address because both were the deployer's
first transaction (nonce 0) on their respective chains.

### Evidence transactions (verified 2026-11-28)

| Step | Chain | Hash |
| --- | --- | --- |
| Origin approval (vault approves attacker `0x1111…1111`, max) | Base Sepolia | `0xb129246c19cf2b21395ec67e8604e7efbbf07e7cf27851dba1a0396eedc55fe3` |
| Reactive transaction (`ApprovalSeen`, `RevokeRequested`) | Reactive Lasna | `0x9423a0826fdb7ea02832b1f60ccd0560584375627ed2d94a1ae6660c8e9f4ecb` |
| Callback (revoke, delivered through the callback proxy) | Base Sepolia | `0x7f650aacdfccb418cf6e38c9339748bfd4a7f25d528ef3264644313b7223a229` |

Final allowance after the loop: **0** (verified on-chain). The revoke's own
`Approval(…, 0)` event also triggered the guardian a second time
(`0xa7d009ce339f5f26463178ae64b38e0426fa9487dc211a996097596e191f9d34`), which
correctly ignored it as within policy.
