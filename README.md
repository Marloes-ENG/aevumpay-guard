# AevumPay Guard

**A spend-limited payment vault that lets an autonomous agent pay in `tUSD8` without ever being
trusted with the balance.**

Built for the **QDay Aevum Builder Challenge #1**.

| | |
|---|---|
| Network | QDay Aevum Testnet |
| Chain ID | `44005` (`0xABE5`) |
| Native gas token | `tQDAY` (18 decimals) |
| Stablecoin | `tUSD8` — `0x456569838f1d43009A91ebA4263147Afd7233483` (6 decimals, proxy) |
| RPC | `https://rpc-test.qday.info` |
| Explorer | `https://explorer-test.qday.info` |
| Contract | `<DEPLOYED_CONTRACT_ADDRESS>` |
| Deploy tx | `<DEPLOY_TX_HASH>` |
| Source on explorer | `<VERIFICATION_LINK>` |
| Toolchain | Foundry 1.10.1 (`forge`, `cast`), Solidity `0.8.24`, EVM `shanghai`, Python 3.11 |

> **Deployment status: not yet broadcast.** The deployer
> `0xE3cB64fCD7069D4be42895422dB6ACd72473262D` holds 0 tQDAY, so the pre-broadcast gate refuses and
> `make deploy` exits before signing anything. Every contract, test, script and rehearsal result
> below is real and reproducible locally; the three placeholders above are filled from
> `broadcast/DeployAevumPayGuard.s.sol/44005/run-latest.json` the moment the gate opens. Nothing in
> this repository reports a local fork run as a live deployment.

---

## 1. The problem

An agent that pays for things needs a key. A key that can move a balance is a key that can drain it,
and an agent's key is the most exposed key in the system: it sits in a process that takes untrusted
input, calls external services, and runs unattended for days.

The usual answers are both bad:

- **Give the agent the balance.** One prompt injection, one compromised dependency, one bad
  retry loop, and the treasury is gone. There is nothing to revoke and no record to audit.
- **Keep the agent out entirely.** Every payment becomes a human signature, which defeats the point
  of an autonomous agent.

AevumPay Guard takes the third route. The owner deposits `tUSD8` into a vault contract and issues the
agent a **session**: a signed-on-chain grant with a maximum per transaction, a rolling 24-hour
budget, a recipient allowlist and a hard expiry. The agent can spend inside that envelope without
the owner, and cannot step outside it at all. The owner can revoke in one transaction, at any moment,
with no cooperation from the agent.

The guarantee is narrow and deliberate: **the worst thing a fully compromised agent key can do is
spend its own session's remaining allowance to already-approved recipients before the owner
revokes.** It cannot reach another owner's funds, exceed a cap, outlive an expiry, pay an unknown
address, or take anything out of the vault that was not first deposited into it.

## 2. Architecture

One contract, `src/AevumPayGuard.sol`, plus a thin client layer. There is no proxy, no upgrade path
and no admin key that can move user funds.

```
                    ┌──────────────────────────────────────────┐
   owner  ─────────▶│  deposit(amount)                         │
   (holds tUSD8)    │      └─▶ vaultBalance[owner] += amount   │
                    │                                          │
                    │  createSession(agent, maxPerTx,          │
                    │                dailyCap, duration)       │
                    │      └─▶ Session{ caps, expiry, id }     │
                    │                                          │
                    │  setRecipientAllowed(recipient, allowed) │
                    │  revokeSession(agent)     ← one tx, any time
                    └────────────────┬─────────────────────────┘
                                     │
   agent (untrusted key) ────────────┤ executeAgentPayment(owner, recipient, amount, invoiceRef)
                                     │   paused?          → revert
                                     │   session active?  → revert if not / revoked
                                     │   block.timestamp  → revert at or after expiresAt
                                     │   allowlist        → revert if recipient unknown
                                     │   amount ≤ maxPerTx→ revert
                                     │   spend + amount ≤ dailyCap over trailing 24h → revert
                                     │   vaultBalance ≥ amount → revert
                                     ▼
                              transfer tUSD8 → recipient
```

**Ledger, not `balanceOf`.** The vault tracks `vaultBalance[owner]` and `totalVaultLiability`
itself. A token donation, a fee-on-transfer token, or any outside transfer into the contract address
grants no spending power. The accounting token is fixed at deploy: the constructor reads
`decimals()` once, requires exactly `6`, stores it as an immutable, and refuses any token that does
not answer.

**Rolling window, not a resetting counter.** Every payment is appended to a per-session log of
`(timestamp, amount)` packed into one storage slot. Before each payment the head pointer drops every
record older than 24 hours, and the sum of what remains is the spend so far. A burst at 23:59 does
not become free at 00:00. A fresh session starts a fresh window.

**Checks-effects-interactions throughout.** The ledger, the spend record and the log entry are all
final before the token transfer is attempted, and every token-touching entry point holds a mutex. A
hostile token that calls back into the vault mid-transfer re-enters a contract that has already
recorded the spend, and hits the mutex before it can act.

**Pause is not custody.** The guardian can pause, which blocks new deposits and all agent payments.
Owner withdrawals stay open while paused, on purpose: a pause must never trap a depositor's own
money. There is no function anywhere in the contract that moves one owner's balance to another
address, including for the guardian.

**Two-step handover.** `transferGuardian` nominates, `acceptGuardian` confirms. A typo in the new
address cannot orphan the role.

**Full on-chain audit trail.** Every state transition emits an event: `Deposited`, `Withdrawn`,
`SessionCreated`, `SessionRevoked`, `RecipientAllowedSet`, `AgentPaymentExecuted`,
`PauseStatusChanged`, `GuardianTransferStarted`, `GuardianTransferred`. `AgentPaymentExecuted`
carries owner, agent, recipient, amount, the session's spend-to-date inside the window, the session
id, and both the raw `invoiceRef` string and its `keccak256` hash, so an off-chain ledger can
reconcile against the chain line by line without trusting the agent's own logs.

### Why these ceilings are in the contract

A session is created by the vault owner, who is the party being protected — so it would be
reasonable to let them choose any caps they like. Two absolute ceilings exist anyway, as defence in
depth against a single compromised owner key:

| Constant | Value | Purpose |
|---|---|---|
| `MAX_PER_TX_CEILING` | 250,000 tUSD8 | no session can ever authorise a single larger payment |
| `MAX_DAILY_CAP_CEILING` | 1,000,000 tUSD8 | no session can ever authorise more than this per rolling day |
| `MIN_SESSION_DURATION` | 60 s | a session is never a no-op |
| `MAX_SESSION_DURATION` | 30 days | a session cannot outlive a month, so a forgotten grant self-heals |
| `SPEND_WINDOW` | 24 h | the rolling budget window |

## 3. Security invariants

The test suite asserts these directly, not by example but as properties.

| # | Invariant | Where it is enforced | How it is checked |
|---|---|---|---|
| 1 | The vault never owes more than it holds, and never holds more than it owes: `vaultSurplus() == 0` and `stablecoin.balanceOf(guard) == totalVaultLiability` | deposit / withdraw / payment all move both numbers in the same step | `invariant_BooksAreExactlyBalanced` — stateful fuzz over every mutating entry point |
| 2 | No session can ever spend past its per-tx cap or its rolling 24 h cap | `maxPerTx` check, then `spentInWindow + amount > dailyCap` after pruning | `invariant_CapsAreNeverBreached` — stateful fuzz |
| 3 | A payment never lands at or after `expiresAt` | `block.timestamp >= expiresAt` → revert | boundary tests either side of expiry, by the second |
| 4 | A revoked session cannot spend, even if it has not expired | `_revoke` clears `active`, records `revokedAt`; later payments revert | revoke then pay, twice-revoke, guardian revoke |
| 5 | An agent can only ever reach its own owner's vault | session keyed `sessions[owner][agent]` | cross-owner payment attempt |
| 6 | No payment can reach an address the owner has not allowlisted | `recipientAllowed[owner][recipient]` | allowlist default-deny, per-owner scoping |
| 7 | Token donations and fee-on-transfer tokens create no spendable balance | internal ledger only, `_pullExact` / `_pushExact` verify exact deltas | hostile-token suite |
| 8 | Reentrancy through a malicious token cannot double-spend | mutex + effects-before-interactions | reentrancy via `transfer` and via `deposit` |
| 9 | A paused vault still lets every owner withdraw | pause check excludes `withdraw` | pause then withdraw |
| 10 | Guardian is never the zero address and cannot be taken over in one step | `transferGuardian` / `acceptGuardian` | handover tests |

## 4. Verification results

All figures below come from a real run in this repository, not estimates.

### Tests

```
forge test  →  76 tests passed, 0 failed, 0 skipped
               unit and boundary tests covering every revert path
               4 fuzz tests, 256 runs each
               2 stateful invariants over a randomised handler
```

### Contract size and cost

| Metric | Value |
|---|---|
| Runtime bytecode | **9,805 bytes** (EIP-170 limit 24,576 — 40% of budget) |
| Deployment gas | **2,909,943** measured in a fork rehearsal; scripts budget 3,000,000 |
| `executeAgentPayment` gas | median **126,770** over the unit suite |
| Deploy cost at 0.3 gwei | **~0.0009 tQDAY** |

Gas on this chain needs one footnote, because the obvious estimate is wrong by 3.5×. The base fee is
7 wei and the chain is idle; `eth_gasPrice` reports 1 gwei, which is the node's *suggestion* (what
the faucet relay habitually pays), not a floor. A transaction priced at 1 to 1000 wei is rejected only
for insufficient funds, never as underpriced. `forge script` prices at the node suggestion unless
told otherwise, so both the deployment target and the dry run pin `--with-gas-price` to
`QDAY_GAS_PRICE_WEI`, default 0.3 gwei.

| Scenario | Gas price | Creation cost |
|---|---|---|
| Absolute floor | 8 wei | ~0.000000000024 tQDAY |
| **Planned (what is broadcast)** | **0.3 gwei** | **~0.0009 tQDAY** |
| Node suggestion (ceiling, shown only) | 1 gwei | ~0.003 tQDAY |

### Fork rehearsal

`make rehearse` starts an Anvil fork of the live chain at its current head, runs the full deployment
script against it, reads the new contract back, runs the live verifier against it, then deletes the
fork's broadcast artefacts so a rehearsal receipt can never sit where a live record belongs.

| Field | Value |
|---|---|
| Fork block | 5,133,357 in the recorded run (the head moves; a re-run forks later) |
| Deployed address (**local only, never live**) | `0xC8Fe6251E36f57Ed118a71F8Ed833884b4CC0497` |
| Gas used | 2,909,943 |
| Runtime code | 9,805 bytes, byte-identical to the build artefact |
| Deploy readback | stablecoin, decimals 6, guardian, unpaused, zero liability, no sessions — all matched |
| Live verifier | **20 checks run, 20 passed, 0 failed** |

The rehearsal address is the same on every run because it is `CREATE` from a deployer at nonce 0, which
is what makes it a useful rehearsal and a useless deployment record.

Afterwards, on the live chain: deployer nonce 0, balance 0, no code at the rehearsal address. The
fork cannot leak a transaction to the testnet.

## 5. What the verifier checks

`script/VerifyAevumPayGuard.s.sol` is read-only and exits non-zero on any failure. Against a
deployed address it asserts: chain is 44005 (`block.chainid`, not the RPC's word for it); the
address has code and is inside the EIP-170 limit; `stablecoin()` is the expected tUSD8;
`stablecoinDecimals()` is 6 and the token still reports 6; `guardian()` is set, matches the recorded
deployer when `DEPLOYER_ADDRESS` is set, with no handover pending; the vault is not paused; the
liability ledger is empty; `sessionCount()` is 0; `vaultSurplus()` is 0; and the five constants match
their expected values.

Twenty call sites, twenty checks on a run where `DEPLOYER_ADDRESS` is set.

## 6. Reproducing all of it

Everything below runs locally and sends nothing.

```bash
# 0. Toolchain
curl -L https://foundry.paradigm.xyz | bash && foundryup    # forge/cast 1.10.1
git clone --recurse-submodules <this-repo> && cd aevumpay-guard
make doctor                       # tooling and .env hygiene

# 1. Build, format, lint
make build                        # forge build
make fmt                          # forge fmt (house style is in foundry.toml)
forge lint                        # nothing reported; two advisories excluded, see §7

# 2. Full test suite — 76 tests
make test

# 3. Live network preflight, read-only, no wallet needed
make preflight                    # chain id, tUSD8 bytecode/decimals/supply, deployer balances

# 4. Full deploy + readback + verify against a fork of the live chain
make rehearse                     # ends with "20 passed, 0 failed", then scrubs its artefacts
```

To reproduce the deployment on the live testnet, fund the deployer with ~0.001 tQDAY and follow
`docs/DEPLOYMENT.md` section 7. The short version:

```bash
make balances                     # expect tQDAY >= 0.0009
make gate                         # expect VERDICT: READY
make deploy-sim                   # dry run at the pinned price, sends nothing
make deploy                       # broadcast
make verify-live GUARD=<DEPLOYED_CONTRACT_ADDRESS>
make verify-source GUARD=<DEPLOYED_CONTRACT_ADDRESS>   # best effort, explorer-dependent
```

`make deploy` depends on `make gate`, so it cannot broadcast while the deployer is unfunded: the gate
exits non-zero and make stops before any transaction is built. The proof that it is a real gate and
not a warning is mechanical — the gate exits 1 and no run record is written under `broadcast/`.

## 7. Repository layout

```
.
├── src/AevumPayGuard.sol              the vault: sessions, caps, allowlist, ledger, pause
├── test/AevumPayGuard.t.sol           unit, boundary, fuzz and stateful invariant tests
├── test/mocks/MockERC20.sol           configurable token: decimals, fee-on-transfer, reentrancy
├── script/DeployAevumPayGuard.s.sol   chain 44005 only; 5 pre-signature guards; post-deploy readback
├── script/VerifyAevumPayGuard.s.sol   read-only live verifier, 20 checks
├── ops/deploy-gate.sh                 pre-broadcast gate: chain, token, balance, three cost figures
├── ops/preflight.sh                   live network verification
├── ops/rehearse-local.sh              fork rehearsal that cleans up after itself
├── agent/wallet_generate.py           generates a deployer key into .env, never prints it
├── docs/DEPLOYMENT.md                 live vs local records, funded-state runbook
├── docs/SUBMISSION.md                 submission checklist + demo walkthrough
├── docs/DORA_HACKS.md                 project description as submitted
├── Makefile                           every check and every live action runs through here
└── foundry.toml                       solc 0.8.24, evm shanghai, lint exclusions with reasons
```

## 8. Safety rules this repository holds itself to

- Private keys exist **only** in `.env` (gitignored, mode 600). The deploy script reads the key with
  `vm.envUint` inside the script and hands it straight to `vm.startBroadcast`, so it never appears
  on a command line, in `ps`, or in a log. No key is printed, committed or logged anywhere.
- Local fork artefacts live under `broadcast/.../44005/` only for the duration of a rehearsal and are
  scrubbed by `make rehearse`; the live section of `docs/DEPLOYMENT.md` is filled only from a real
  broadcast receipt, cross-checked against the explorer.
- Reports state which chain a number came from. A fork run is always labelled local.

## 9. Reference

- Chain parameters: <https://wiki.qday.info/Knowledge/reference/chains>
- Developer guide: <https://wiki.qday.info/Knowledge/technical/developer-guide/network-configuration>
- Build on QDay: <https://qday.io/build>
