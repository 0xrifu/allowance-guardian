# Allowance Guardian — Demo Video Script (< 3:00)

Recorded from the real testnet loop. No simulated footage: every hash shown in
the video is one of the submission's evidence hashes.

## 0:00–0:25 — The problem

Screen: title card, then a wallet approval prompt for an unlimited allowance.

Narration: "Approval drains steal funds with a single signature. A user
approves a look-alike site once, and the attacker can spend everything, forever.
Wallets warn, but nothing acts. Allowance Guardian acts."

## 0:25–0:55 — The setup

Screen: architecture diagram (vault on Base Sepolia, reactive contract on
Lasna), then the deployed contract addresses.

Narration: "The vault holds the tokens. A Reactive Contract on Lasna subscribes
to the token's Approval events on Base Sepolia. There is no bot and no server:
the approval event itself is the trigger."

## 0:55–1:40 — The attack

Screen: terminal/explorer. `approveSpender(attacker, MAX)` is sent; the
allowance reads back as unlimited.

Narration: "Here the vault approves an attacker address for the maximum amount,
exactly what a drainer asks for. The Approval event lands on Base Sepolia."

## 1:40–2:25 — The reaction

Screen: Lasna explorer showing the reactive transaction (`ApprovalSeen`,
`RevokeRequested`), then the Base Sepolia callback transaction and the
allowance reading 0.

Narration: "The reactive contract sees the approval, checks it against the safe
limit, and requests a callback. The vault re-checks its own policy and revokes
the approval. The allowance is zero, and the attacker got nothing."

## 2:25–2:55 — Policy and close

Screen: a small approval and a trusted spender approval staying untouched;
closing card with repo link.

Narration: "Small approvals and trusted spenders are left alone; policy is
enforced on both sides. Allowance Guardian: set it, and forget it, because the
chain itself is watching."
