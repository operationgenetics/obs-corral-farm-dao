# ObsCorral Farm DAO

Off-grid coral restoration DAO for **Arbitrum One**, with treasury custody gated by a
humanoid robot's hybrid post-quantum MCU.

- Canonical contract: **`src/ObsCorralFarmDAO.sol`** (this is the only contract; there are no others)
- Tests: `test/ObsCorralFarmDAO.t.sol` — **60 tests, all passing** (incl. 2 fuzz suites @ 2,000 runs), plus 8 backend decoder tests
- Runtime size: **15,125 B** of the 24,576 B EIP-170 limit

## Hardcoded addresses

| Role | Address |
|---|---|
| OBS token ($0BS) — bonding-curve oracle **and** vault asset | `0x57f77AeD5605Be539C055A56fB267D38d794Ec4A` |
| Pqcwots PQC verifier (wired at deploy) | `0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588` |
| Master controller — robot setup, then sealing | `0xaF570ce3b32D765b1236635B0f541a7487A1fB8e` |

## Deploy

```bash
forge build          # compile
npm install          # once
npm run deploy       # QR code -> scan in MetaMask mobile -> approve
```

The constructor takes **zero arguments**. Every address, threshold and rule is a
compile-time constant. Nothing to fill in, no `.env`, no config file. `deploy.js`
refuses to run if the constructor ever gains an argument or the contract exceeds
the size limit.

## Operator runbook

All steps are signed by `0xaF57…fB8e`.

1. **`setupRoomieRobotAndLock(robot, ecdsaPubKey, pqcPubKey)`** — callable the moment
   the contract is deployed, with placeholder keys. Re-callable any number of times.
   Call it again with the real MCU keys when the Roomie hardware arrives; the previous
   MCU is fully retired (deauthorized, all its PQC keys deactivated) in the same call.
   The 64-byte ECDSA public key must hash to the robot address, so a mismatched key
   cannot be bound.
2. **`setPQCVerifier(verifier)`** — optional, pre-seal only. The Pqcwots verifier is
   already wired at deploy; this only changes it (or disables it to `address(0)` for
   commit-reveal mode) before sealing.
3. **`revokeUpdatesAndSealForever()`** — **irreversible.** Sets `sealedForever`. After
   this the master wallet has no powers at all and no key can ever be rotated.

Robot operations (`robotAuthorizeSpending`, `robotCompleteMilestone`, …) only become
callable *after* sealing.

## Charter rules, enforced on chain

| Rule | Constant / mechanism |
|---|---|
| Vault unlocks at 5B DAI raised | `FUNDING_GOAL_DAI`, `checkAndUnlockFunds()` |
| 100 LP issued monthly, expires unused | `MONTHLY_LP_GRANT`, balance keyed by month bucket |
| 50 LP to open a proposal | `PROPOSAL_COST` |
| 1 LP = 1 vote, splittable across proposals | `vote(id, support, lpAmount)` |
| Members vote on the recipient, not just the amount | `payee` is fixed in the proposal; the robot cannot redirect |
| Max 20,000 members | `MAX_MEMBERS` |
| Members can never be kicked | no kick function exists anywhere |
| Members may burn their own seat | `burnMembership()` |
| Scuba certification required to dive | enforced in `enrollInTrip` |
| Anti-congestion headcount split | `MAX_HEADCOUNT_PER_SITE` = 250, roster capped at the voted headcount |
| MCU re-authorizes every 2 months | `ROBOT_AUTH_INTERVAL` = 60 days |
| Projects metered, not lump-summed | `MIN_TRANCHE_INTERVAL` = 14 days between milestone tranches |
| Anti-dump spend cap | `MAX_WINDOW_BPS` = 2.5% of vault per authorization window |
| Coral IVF funding floor | `IVF_RESERVE_BPS` = 15% of vault, untouchable by non-IVF work |
| HQ, off-grid, logistics, R&D | `HQ_LOCATION`, `OFF_GRID_SYSTEMS`, `LOGISTICS_TECH`, `INNOVATIONS` |

The robot cannot invent spending. `robotActivateProject` requires a proposal that was
**finalized and passed** the LP vote, so the voting system is what authorizes funds. It
pays the `payee` named in the proposal, and each proposal can fund exactly one project.
Milestone tranches additionally require: funds unlocked, an open authorization window,
the 14-day timeout elapsed, the window cap not exceeded, and the IVF floor intact.
The final tranche only lands once every milestone is done.

## Biometrics

Biometric templates live **only** on the robot's MCU and are never written on chain.
The contract stores the MCU's **public key** only, and uses it to verify signatures.

## PQC verification

Signatures are `[65-byte ECDSA][uint16 len][PQC sig][uint16 len][PQC pubkey]`.
Both layers are mandatory — a bare 65-byte ECDSA signature is rejected, and the PQC
public key must hash to a registered, still-active key bound to that signer.

The PQC signature itself is checked one of two ways:

- **Verifier installed** (default): `IPQCVerifier.verify()` is called natively on chain.
  The Pqcwots verifier is wired at deploy (`0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588`).
  Full ML-DSA/Dilithium verification in EVM bytecode is not gas-viable today, so this
  hook is where a precompile or an optimized verifier gets plugged in.
- **No verifier** (`setPQCVerifier(address(0))`, pre-seal only): a **commit–reveal**
  binding. The signer publishes
  `keccak256(signer, messageHash, keccak256(pqcSig), keccak256(pqcPubKey))` in an
  earlier block, then reveals. The commitment is blinded, single-use, and binds that
  exact signature to that exact message, signer and key.

Choose before sealing: the verifier can only be changed pre-seal.

## Off-grid

Deployment needs a WalletConnect relay and an Arbitrum RPC endpoint and nothing else —
no hosted backend, no API keys. Point `ARBITRUM_RPC` at your own node to run against
local infrastructure. All physical infrastructure constants specify solar, battery
storage and atmospheric water generation.

## Backend (optional event indexer / API)

`backend/` is a small, dependency-light Node/ethers module for consumers that want to
serve proposal state from chain logs. It does **not** trust the ABI's `indexed` flags:
it decodes each corral event by its **topic layout** (derived from the emitted bytecode).

| Event | Log | topic1 | topic2 | data |
|---|---|---|---|---|
| `ProposalCreated(uint256,address,uint8,uint256,uint256)` | LOG3 | `id` | `proposer` | `category, budgetOBS, deadline` |
| `Voted(uint256,address,bool,uint256)` | LOG3 | `id` | `voter` | `support, weight` |
| `ProposalFinalized(uint256,bool,uint256,uint256,uint256)` | LOG2 | `id` | — | `passed, forVotes, againstVotes, quorum` |

`ProposalStore.applyLog()` folds logs into an API-shaped view; on `ProposalFinalized`
it flips `status` from `open` to `finalized` and records `passed`, the final tally and
quorum. `joinDAO()` is **non-payable** — send `value: 0`.

```js
const { decodeCorralLog, ProposalStore } = require("./backend");
const store = new ProposalStore();
store.applyLog(log);                // ProposalCreated / Voted / ProposalFinalized
store.getProposal("42");            // status: "open" | "finalized", passed, votes, …
```

Run `npm run test:backend` for the decoder/lifecycle regression tests.

## Security posture

Fixed during the audit pass, each with a regression test:

| Issue | Severity | Resolution |
|---|---|---|
| Contract exceeded EIP-170 and could not be deployed | blocker | optimizer + via-IR; now 15,151 B |
| A 65-byte ECDSA signature bypassed the PQC layer entirely | critical | both layers mandatory; bare ECDSA reverts |
| `_verifyPQCLayer` passed if the signer merely *had* a key | critical | key must match the message's committed key hash |
| The robot could re-activate one approved budget repeatedly | critical | `proposalActivated` guard |
| The robot chose the payee; the vote only approved an amount | high | `payee` bound to the proposal |
| Non-standard ERC20 (no return value) would revert or no-op | high | SafeERC20-style `_safeCall` + codeless-address check |
| "Immutable" left 4 admin functions live post-revocation | high | every admin path reverts once sealed |
| 2-month authorization was decorative | high | spending reverts outside an open window |
| Unbounded loop over signer keys | medium | O(1) `activeKeyHash` lookup |
| Quorum movable by joins/burns after a proposal opened | medium | quorum snapshotted at creation |
| `completed` written after the external transfer | medium | strict checks-effects-interactions + `nonReentrant` |
| A copied commitment bricked the signer's own transaction | low | `commitPQCSignature` is idempotent |

Signature malleability is rejected (high-`s` and `v` outside {27,28}), all robot actions
are nonce-ordered against replay, and the bonding-curve oracle read is wrapped in
`try/catch` so a non-conforming token can never brick the DAO.

**Known and accepted:** sealing is irreversible. If the MCU is lost or destroyed after
`revokeUpdatesAndSealForever()`, the treasury is unrecoverable. This is the chosen
design. Run unsealed until the hardware is in hand and proven.

## Test

```bash
forge test -vv                      # 60 contract tests
npm run test:backend                # 8 event-decoder / lifecycle tests
FOUNDRY_FUZZ_RUNS=2000 forge test   # deep fuzz
slither src/ObsCorralFarmDAO.sol    # static analysis
```
