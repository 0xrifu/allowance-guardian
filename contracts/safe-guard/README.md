# Safe Guard adapter for Allowance Guardian

This directory contains a self-contained Foundry proof of a Safe Guard
adapter for Allowance Guardian. It is a local proof only: no Safe
deployment, no mainnet transaction, and no integration test against a
deployed Safe are claimed here.

## Flow

1. A Safe installs `SafeAllowanceGuard` as its guard.
2. Before execution, Safe calls `checkTransaction` with the transaction
   target, calldata, operation, and sender context.
3. The guard rejects calls from anyone other than the configured Safe and
   rejects delegatecalls.
4. For direct ERC20 spend calldata (`approve`, `increaseAllowance`,
   `transfer`, and `transferFrom` from the Safe), the guard checks:
   - the counterparty is allowlisted,
   - the amount is within the per-transaction cap,
   - the amount fits in the remaining daily cap.
5. A passing check reserves the amount. Safe then calls
   `checkAfterExecution`; success commits the reservation to the daily
   total, failure releases it.

## Scope and limits

- The guard inspects top-level Safe transaction calldata only. Nested
  calls inside another contract are outside this proof.
- Counterparty means the spender for allowance grants and the recipient
  for transfers.
- Zero-amount approvals are treated as revokes and are not counted.
- Daily rollover is monotonic: a backwards clock does not reset the
  current day's total.

## Run

```bash
forge test
```
