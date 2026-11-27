# Allowance Guardian — Deployments

Deployer (throwaway testnet wallet): `0x3A59b37f98992B07A2e3E87cB262F128CA90DFa1`

| Contract | Chain | Address |
| --- | --- | --- |
| MockUSDC | Base Sepolia (84532) | `0xB1b30C7f98091F1946AF5C0C3D8dfE5226F87B1e` |
| AllowanceGuardian | Reactive Lasna (5318007) | `0xB1b30C7f98091F1946AF5C0C3D8dfE5226F87B1e` |
| GuardianVault | Base Sepolia (84532) | `0x6977dFB103d98b49eb9c399F14044043608DC95D` |

The token and the guardian share an address because both were the deployer's
first transaction (nonce 0) on their respective chains.

## Evidence transactions (verified 2026-11-28)

| Step | Chain | Hash |
| --- | --- | --- |
| Origin approval (vault approves attacker `0x1111…1111`, max) | Base Sepolia | `0xb129246c19cf2b21395ec67e8604e7efbbf07e7cf27851dba1a0396eedc55fe3` |
| Reactive transaction (`ApprovalSeen`, `RevokeRequested`) | Reactive Lasna | `0x9423a0826fdb7ea02832b1f60ccd0560584375627ed2d94a1ae6660c8e9f4ecb` |
| Callback (revoke, delivered through the callback proxy) | Base Sepolia | `0x7f650aacdfccb418cf6e38c9339748bfd4a7f25d528ef3264644313b7223a229` |

Final allowance after the loop: **0** (verified on-chain). The revoke's own
`Approval(…, 0)` event also triggered the guardian a second time
(`0xa7d009ce339f5f26463178ae64b38e0426fa9487dc211a996097596e191f9d34`), which
correctly ignored it as within policy.
