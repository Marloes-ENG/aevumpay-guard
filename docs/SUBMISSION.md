# Submission checklist and demo walkthrough

**Challenge:** QDay Aevum Builder Challenge #1 · **Target:** QDay Aevum Testnet (chain 44005)
**Repository:** `/workspace/aevumpay-guard`

Two things live in this file: the checklist to work through before pressing submit, and the demo
script to follow when recording or presenting. Both are written so that every line can be executed on
a machine with no funding — the deploy rows are the only ones that wait on the faucet.

---

## Part 1 — Submission checklist

Tick top to bottom. Each row names the command that proves it, and the expected output. Anything
that fails is a blocker for submission, not a caveat to mention.

### A. Repository integrity

| # | Item | Prove it with | Expected |
|---|---|---|---|
| A1 | Working tree is clean, nothing uncommitted | `git status --porcelain` | empty |
| A2 | `.env` is untracked and ignored | `git check-ignore -v .env` | prints the `.gitignore` rule |
| A3 | No key material anywhere in the repo or history | `git log -p --all \| grep -nE '0x[0-9a-fA-F]{64}\|PRIVATE_KEY=0x'` | no output |
| A4 | No local fork address presented as live | `grep -rn 'C8Fe6251E36f57Ed118a71F8Ed833884b4CC0497' .` then check every hit says local/fork | local only |
| A5 | Every live placeholder is a placeholder | `grep -rnE '<(DEPLOYED_CONTRACT_ADDRESS\|DEPLOY_TX_HASH\|VERIFICATION_LINK)>' README.md docs/` | present, unfilled |
| A6 | README reflects Phase 3, not an earlier phase | read `README.md` top to bottom | no "not started", no stale phase text |
| A7 | `docs/DEPLOYMENT.md` §7 runbook is intact | `sed -n '190,352p' docs/DEPLOYMENT.md` | funded-state runbook present |
| A8 | Solidity sources are complete, no TODO or placeholder bodies | `grep -rnE 'TODO\|FIXME\|revert\("not implemented' src/ script/ test/` | no output |

### B. Build and test, from clean

| # | Item | Command | Expected |
|---|---|---|---|
| B1 | Toolchain present | `make doctor` | forge and cast reported, no secret-hygiene warnings |
| B2 | Build from scratch | `make clean && make build` | compiles, 0 errors |
| B3 | Formatting is clean | `make fmt && git diff --stat` | no diff |
| B4 | Lint | `forge lint` | nothing reported (two advisories excluded in `foundry.toml`, each with a reason) |
| B5 | Full suite | `make test` | **76 tests passed, 0 failed, 0 skipped** |
| B6 | Invariants actually ran | `forge test -vv \| grep invariant` | `invariant_BooksAreExactlyBalanced`, `invariant_CapsAreNeverBreached` both PASS |
| B7 | Fuzz runs are real | `forge test -vv \| grep testFuzz` | 4 tests, 256 runs each |
| B8 | Bytecode size | `forge build --sizes` | AevumPayGuard 9,805 B, under the 24,576 limit |
| B9 | `executeAgentPayment` cost | `forge test --gas-report \| grep executeAgentPayment` | median ≈ 126,770 |

### C. Live-network facts, read-only

| # | Item | Command | Expected |
|---|---|---|---|
| C1 | RPC answers on the right chain | `make network` | chain id 44005 |
| C2 | tUSD8 is real and is 6 decimals | `make preflight` | bytecode present, decimals 6, supply reported |
| C3 | Deployer balance | `make balances` | 0 tQDAY until funded |
| C4 | Gate refuses a 0-balance deployer | `make gate` | `VERDICT: BLOCKED — no transaction was sent.`, exit 1 |
| C5 | The gate really stops the deploy | `make deploy` | stops at the gate, no broadcast record written |

### D. Fork rehearsal

| # | Item | Command | Expected |
|---|---|---|---|
| D1 | Deploy, readback and verify against live state | `make rehearse` | 20 checks run, 20 passed, 0 failed |
| D2 | Rehearsal cleaned up after itself | `find broadcast -name 'run-latest.json'` | no output — no run record left behind |
| D3 | Live chain untouched by the rehearsal | `make balances && cast nonce 0xE3cB64fCD7069D4be42895422dB6ACd72473262D --rpc-url https://rpc-test.qday.info` | nonce still 0 |

### E. Live deployment — **blocked until the faucet funds the deployer**

| # | Item | Command | Expected |
|---|---|---|---|
| E1 | Deployer funded with ~0.001 tQDAY | `make balances` | tQDAY ≥ 0.0009 |
| E2 | Gate opens | `make gate` | `VERDICT: READY`, exit 0 |
| E3 | Dry run emits nothing | `make deploy-sim` | simulation succeeds, no tx hash |
| E4 | Broadcast | `make deploy` | tx hash + address in the receipt |
| E5 | Read back on chain | `make verify-live GUARD=0x…` | 20 passed, 0 failed |
| E6 | Publish source (best effort) | `make verify-source GUARD=0x…` | explorer link, or a documented explorer limitation |
| E7 | Fill the three placeholders everywhere | `grep -rn '<DEPLOYED_CONTRACT_ADDRESS>\|<DEPLOY_TX_HASH>\|<VERIFICATION_LINK>' .` | no output |
| E8 | Record the live row in `docs/DEPLOYMENT.md` §1 from the real receipt only | read §1 | address, tx, block, gas, deployer all from `run-latest.json` |

### F. Written deliverables

| # | Item | Where | State |
|---|---|---|---|
| F1 | README — problem, architecture, invariants, results, reproduction | `README.md` | complete |
| F2 | Project description for the form | `docs/DORA_HACKS.md` | complete, placeholders marked |
| F3 | Deployment record + funded-state runbook | `docs/DEPLOYMENT.md` | §1 pending a real broadcast; §7 intact |
| F4 | Demo walkthrough | `docs/SUBMISSION.md` §2 (this file) | complete |
| F5 | Statements that distinguish local from live are present everywhere | `README.md`, `docs/DORA_HACKS.md` | complete |

### G. Form submission

| # | Item | State |
|---|---|---|
| G1 | Project name, tagline, tracks chosen | from `docs/DORA_HACKS.md` |
| G2 | Repository URL reachable by a judge without a login | to confirm |
| G3 | Contract address, deploy tx, verification link pasted | blocked on E4–E6 |
| G4 | Test count and gas figures match a fresh run, not a stale note | re-run B5 and B9 before pasting |
| G5 | Demo video or written walkthrough attached | from §2 |

---

## Part 2 — Demo walkthrough

Six minutes. Every command is copy-paste, and nothing here sends a transaction until the last
section, which is marked and is skippable.

### 0:00 — Open on the claim (45 s)

> "An agent that pays for things needs a private key. Give it the balance and one bad input drains
> the treasury; keep it out and every payment needs a human. AevumPay Guard is the middle: an owner
> deposits tUSD8 into a vault and gives the agent a session with a per-transaction cap, a rolling
> daily budget, a recipient allowlist and an expiry. The agent can spend inside that envelope and
> cannot step outside it. The owner can revoke in one transaction, at any moment, without the agent's
> cooperation."

Say the worst case out loud, because it is the point: *a fully compromised agent key can spend at
most its own remaining allowance, to already-approved recipients, before the owner revokes.*

### 0:45 — Show the contract surface (45 s)

```bash
grep -nE 'function (deposit|withdraw|createSession|revokeSession|setRecipientAllowed|executeAgentPayment|previewPayment)' src/AevumPayGuard.sol
```

> "Ten external functions. The owner has deposit, withdraw, createSession, revokeSession and
> setRecipientAllowed. The guardian has setPaused and a two-step handover. The agent has exactly one
> way to move money: executeAgentPayment. And previewPayment is read-only, so a client can predict a
> rejection without burning gas."

Point at what does **not** exist: no upgrade function, no rescue function, no sweep, no function that
moves one owner's balance to another address — including for the guardian.

### 1:30 — The four limits, in code (60 s)

```bash
sed -n '384,450p' src/AevumPayGuard.sol      # the enforcement path
sed -n '551,600p' src/AevumPayGuard.sol      # _pruneExpired: the rolling window
```

> "This is the whole enforcement path, in order: paused, session active, not expired by
> `block.timestamp`, recipient allowlisted, amount non-zero and within maxPerTx, vault balance
> sufficient, and rolling-window spend plus this amount within the daily cap. Every one of those is a
> revert. Then effects, then the transfer, under a mutex."

```bash
grep -n 'function _pruneExpired' -A 20 src/AevumPayGuard.sol
```

> "The daily cap is a rolling window, not a counter that resets at midnight. Payments are logged as
> timestamp-and-amount packed into one slot; before each payment the head pointer drops anything older
> than 24 hours."

### 2:30 — Proof it holds (75 s)

```bash
make test                                   # 76 passed, 0 failed
forge test -vv | grep -E 'invariant|testFuzz'
forge build --sizes | grep AevumPayGuard    # 9,805 bytes
```

> "Seventy-six tests. Four fuzz tests at 256 runs each, and two stateful invariants that randomise
> across every mutating entry point and assert the two things that must never break: the books are
> exactly balanced, and no cap is ever breached. Runtime bytecode is 9,805 bytes against a 24,576
> limit."

If asked for the sharpest test to show, pick these three:

```bash
forge test --match-test test_RollingWindow_IsSlidingNotTumbling -vv
forge test --match-test test_RevokeSession_StopsSpendingImmediately -vv
forge test --match-test test_HostileToken_ReentrancyThroughTransferIsBlocked -vv
```

### 3:45 — The live network, read-only (60 s)

```bash
make network      # chain 44005, latest block
make preflight    # tUSD8 bytecode, 6 decimals, supply, deployer balances
make gate         # VERDICT: BLOCKED — no transaction was sent
```

> "This is the live chain, read-only: chain 44005, tUSD8 at the expected address reporting six
> decimals, the deployer at zero tQDAY. So the gate refuses, and it is a gate and not a warning:
> `make deploy` depends on it, so it exits before anything is signed. There is no `broadcast` record
> because no transaction was built."

```bash
make deploy; echo "exit=$?"; find broadcast -name 'run-latest.json' || echo "no run record"
```

Check the live chain was not touched:

```bash
cast nonce 0xE3cB64fCD7069D4be42895422dB6ACd72473262D --rpc-url https://rpc-test.qday.info
```

### 4:45 — The rehearsal (45 s)

```bash
make rehearse
```

> "This forks the live chain at its current head, deploys the real contract against real tUSD8,
> reads it back, and runs the live verifier — twenty checks, twenty passed — then deletes the fork's
> broadcast artefacts so a rehearsal receipt can never sit where a live record belongs. The address it
> prints is local: `0xC8Fe…0497`. It is never reported as a deployment."

### 5:30 — Cost, and the honest status (30 s)

> "Deployment is 2,909,943 gas. This chain's base fee is 7 wei and `eth_gasPrice` returns 1 gwei,
> which is the node's suggestion rather than a floor — we price at 0.3 gwei, so the deploy costs about
> 0.0009 tQDAY instead of about 0.003. The contract is built, tested and rehearsed and has **not** been
> broadcast: the deployer holds zero tQDAY and the testnet faucet has not funded it. The moment it
> lands, the address, tx hash and verification link fill the three placeholders in the README and the
> submission form, from the broadcast receipt and nothing else."

### Optional — the live deploy, only once E1–E4 are green

```bash
make balances                 # tQDAY >= 0.0009
make gate                     # VERDICT: READY
make deploy-sim               # dry run at the pinned price
make deploy                   # broadcast
make verify-live GUARD=0x…
make verify-source GUARD=0x…
```

> "The deploy script checks five things before it signs: the chain is 44005, the token has code, the
> token reports six decimals, the key in `.env` matches the address we expect, and the balance covers
> three million gas at the broadcast price. If any of them fails it reverts before the signature. Then
> it reads the new contract straight back — stablecoin, decimals, guardian, unpaused, zero liability,
> no sessions — and refuses to report success unless every one matches."

---

## Questions a judge will ask

**"Why not use the token's `allowance` / `transferFrom`?"** An allowance has no expiry, no recipient
restriction and no rolling budget, and it can be raised only by the owner but spent up to the full
amount at any time. A session is a revocable, scoped authority; an allowance is a blank cheque with a
number on it.

**"What if the token is malicious?"** The vault never trusts `balanceOf` for accounting, verifies
exact deltas on every movement, and holds a mutex across the transfer. The test suite includes a mock
with configurable fee-on-transfer and reentrancy; both are rejected.

**"Can the guardian take the money?"** No. There is no function that moves one owner's balance to any
other address. Pause blocks deposits and agent payments; withdrawals stay open, so a pause cannot trap
a depositor's funds.

**"What stops an agent from ignoring its cap?"** The contract, not the agent. The cap is checked
against an on-chain ledger the agent cannot write to, and the spend is recorded before the transfer.

**"Why 24 hours and not a calendar day?"** A calendar day boundary is gameable: spend the full cap at
23:59 and the full cap again at 00:00. A trailing window makes the burst cost 24 hours of budget.

**"Is the expiry really enforced by time?"** Yes — `block.timestamp >= expiresAt` reverts, tested on
both sides of the boundary by the second. Which also means: on a chain whose block timestamps drift
noticeably, treat the expiry as approximate, and the 30-day maximum duration as the real backstop.

**"Why no upgrade path?"** Because the whole promise is that a compromised key cannot reach the
balance. An upgrade function is a function that can reach the balance. Immutability is the feature.

**"What is not handled?"** Rebase-style tokens (balances that change without a transfer) would break
the exact-delta check, so the vault is documented for standard and fee-on-transfer ERC-20s that revert
or under-deliver — the same assumption the accounting decimals check encodes. Native tQDAY is rejected
outright; the vault moves tUSD8 only.
