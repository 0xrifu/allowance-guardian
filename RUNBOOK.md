# Allowance Guardian — Deploy Runbook

Testnet only. No mainnet funds are used anywhere in this runbook.

## Networks

| Chain | Chain ID | RPC | Role |
| --- | --- | --- | --- |
| Base Sepolia | 84532 | `https://sepolia.base.org` | Origin + destination (token, vault) |
| Reactive Lasna | 5318007 | `https://lasna-rpc.rnk.dev/` | Reactive contract |

Fixed addresses (verified live 2026-11-28):

- Reactive system contract: `0x8888888888888888888888888888888888888888`
- Base Sepolia callback proxy: `0x476F44b11F5C942c58f4c8E3d0300E5710743585`
- Base Sepolia lREACT faucet: `0x2afaFD298b23b62760711756088F75B7409f5967` (1 ETH → 100 lREACT, max 5 ETH per request)

## Funding budget

One throwaway deployer address, funded on Base Sepolia only:

| Need | Amount |
| --- | --- |
| Base Sepolia deploys + demo transactions | ~0.005 ETH |
| Vault callback reserves (via proxy `depositTo`) | 0.01 ETH |
| Vault balance | 0.001 ETH |
| lREACT swap through the faucet contract | 0.05 ETH → 5 lREACT |
| **Total** | **~0.07 Base Sepolia ETH** |

Faucet order for a fresh wallet: QuickNode Base Sepolia faucet first (base drip
needs no account and no mainnet balance), Chainlink faucet as fallback (0.5 ETH
drip, wallet connect). Alchemy's faucet requires mainnet history, so a fresh
deployer wallet will not qualify.

Fallback route (QuickNode rejected the fresh deployer on 2026-11-28 for lacking
a mainnet balance): claim Ethereum Sepolia ETH from the Google Cloud Web3
faucet, swap part of it for lREACT through the Sepolia faucet contract
`0x9b9BB25f1A81078C544C829c5EB7822d747Cf434` (same 1:100 rate), and bridge the
rest to Base Sepolia through the canonical L1StandardBridge
`0xfd0Bf71F60660E2f608ed56e1659C450eB113120` (per Base docs) with
`depositETH(uint32,bytes)`. Sepolia RPC: `https://ethereum-sepolia-rpc.publicnode.com`.

Fees follow `p_base * C * (g_used + K)` on both sides. The reactive contract
pays for reactive transactions in lREACT; the vault pays for callbacks in Base
Sepolia ETH. Any outstanding debt blocks execution, so both contracts must stay
funded. Check with `debt(address)` and `reserves(address)` on the system
contract (Lasna) and the callback proxy (Base Sepolia).

## Steps

Environment: `DEPLOYER_KEY` (throwaway testnet key, never committed).

1. Deploy the token on Base Sepolia:

   ```
   forge script script/DeployToken.s.sol --rpc-url base_sepolia --private-key $DEPLOYER_KEY --broadcast
   ```

2. Swap Base Sepolia ETH for lREACT (credits the deployer on Lasna):

   ```
   cast send 0x2afaFD298b23b62760711756088F75B7409f5967 --rpc-url base_sepolia \
     --private-key $DEPLOYER_KEY "request(address)" $DEPLOYER_ADDR --value 0.05ether
   ```

3. Deploy the reactive contract on Lasna, funded at deployment:

   ```
   TOKEN=<token> FUNDING_WEI=5000000000000000000 \
   forge script script/DeployGuardian.s.sol --rpc-url lasna --private-key $DEPLOYER_KEY --broadcast
   ```

4. Deploy the vault on Base Sepolia (mints, deposits, credits reserves):

   ```
   TOKEN=<token> GUARDIAN=<guardian> VAULT_FUNDING_WEI=1000000000000000 RESERVE_WEI=10000000000000000 \
   forge script script/DeployVault.s.sol --rpc-url base_sepolia --private-key $DEPLOYER_KEY --broadcast
   ```

5. Point the guardian at the vault (Lasna):

   ```
   cast send <guardian> "setVault(address)" <vault> --rpc-url lasna --private-key $DEPLOYER_KEY
   ```

6. Verify funding state before the demo:

   ```
   cast call 0x8888888888888888888888888888888888888888 "debt(address)" <guardian> --rpc-url lasna
   cast call 0x476F44b11F5C942c58f4c8E3d0300E5710743585 "debt(address)" <vault> --rpc-url base_sepolia
   cast call 0x476F44b11F5C942c58f4c8E3d0300E5710743585 "reserves(address)" <vault> --rpc-url base_sepolia
   ```

## Demo loop and evidence

1. Origin transaction (Base Sepolia):
   `cast send <vault> "approveSpender(address,uint256)" <attacker> <MAX_UINT256>`
   Record the transaction hash.
2. Reactive transaction (Lasna): find it on the Lasna explorer by the
   `ApprovalSeen` / `RevokeRequested` events of the guardian. Record the hash.
3. Callback delivery record (Lasna):
   `cast call 0x8888888888888888888888888888888888888888 "getCallbacks(uint256)((uint256,address,uint256,uint256,uint256,bytes)[])" <reactive_tx_hash> --rpc-url lasna`
   The record carries the destination transaction hash; `err` empty means success.
4. Destination transaction (Base Sepolia): confirm
   `cast call <token> "allowance(address,address)" <vault> <attacker>` returns 0.

Submission evidence: the three hashes above, deployed addresses, public repo,
demo video under three minutes.
