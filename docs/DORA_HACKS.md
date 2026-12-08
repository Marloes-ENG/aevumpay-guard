# AevumPay Guard — DoraHacks project description

Paste-ready text for the QDay Aevum Builder Challenge #1 submission form. Section headings map to the
form fields; everything below the line is meant to be copied verbatim once the three placeholders are
filled from a real broadcast.

---

## Project name

AevumPay Guard

## Tagline (one line)

A spend-limited `tUSD8` vault that lets an autonomous agent pay without ever holding the balance.

## Track

Stablecoin payments / agent payments.

## Links

- Repository: `<REPO_URL>`
- Contract: `<DEPLOYED_CONTRACT_ADDRESS>`
- Deploy tx: `<DEPLOY_TX_HASH>`
- Verified source: `<VERIFICATION_LINK>`

---

## The problem

An autonomous agent that pays for things needs a private key, and that key is the most exposed
secret in the system: it sits in a process that parses untrusted input, calls external services and
runs unattended. Give it the treasury and one prompt injection or one bad retry loop drains the
balance with nothing to revoke. Keep it out and every payment needs a human signature, which is the
thing the agent was supposed to remove.

The gap is a payment authority that is narrower than custody: the agent can spend inside a policy the
owner sets, and cannot do anything else no matter what happens to its key.

## What we built

`AevumPayGuard` is a single non-upgradeable Solidity 0.8.24 contract on QDay Aevum Testnet (chain
44005) that holds `tUSD8` (6 decimals) on behalf of owners and pays out only through owner-issued
sessions.

An owner deposits `tUSD8`, then creates a session for an agent with four limits: a maximum per
transaction, a rolling 24-hour budget, a recipient allowlist scoped to that owner, and an absolute
expiry (60 seconds to 30 days). The agent then calls one function,
`executeAgentPayment(owner, recipient, amount, invoiceRef)`, and the contract enforces all four
limits plus a pause flag before a single token moves. The owner can revoke in one transaction at any
moment, and the vault has no function that can move one owner's balance to anyone else, including
for the guardian.

The security claim is narrow and testable: **a fully compromised agent key can spend at most its own
session's remaining allowance, to already-approved recipients, before the owner revokes.** It cannot
reach another owner's funds, exceed a cap, act after expiry, pay an unknown address, or withdraw
anything that was not first deposited into that vault.

### How it works

- **Internal ledger, not `balanceOf`.** `vaultBalance[owner]` and `totalVaultLiability` are tracked
  by the vault. A token donation or a fee-on-transfer token creates no spending power. The accounting
  token is fixed at deploy: `decimals()` is read once, required to be exactly 6, and stored as an
  immutable.
- **Rolling window, not a resetting counter.** Each session keeps a log of `(timestamp, amount)`
  packed into one storage slot. Before every payment the head pointer drops records older than 24
  hours; the sum of the remainder is the spend so far. A burst at 23:59 is not free at 00:00.
- **Effects before interactions, with a mutex.** The ledger, the spend record and the log entry are
  final before the transfer, and a hostile token that re-enters hits the mutex.
- **Pause is not custody.** Pausing blocks deposits and agent payments; owner withdrawals stay open,
  because a pause must never trap a depositor's own money.
- **Two-step guardian handover.** Nominate, then accept. A typo cannot orphan the role.
- **Auditable to the invoice.** `AgentPaymentExecuted` emits owner, agent, recipient, amount, the
  session's spend-to-date in the window, the session id, and both the raw `invoiceRef` and its
  `keccak256` hash, so an off-chain ledger reconciles against the chain line by line instead of
  trusting the agent's own logs.

Absolute ceilings exist as defence in depth against a single compromised owner key: no session may
authorise more than 250,000 `tUSD8` per transaction or 1,000,000 per rolling day, and no session may
run longer than 30 days.

## Verification

All of this is reproducible from the repository with no funding and no wallet.

| | |
|---|---|
| Tests | **76 passed, 0 failed** — unit and boundary tests over every revert path, 4 fuzz tests at 256 runs each, 2 stateful invariants over a randomised handler |
| Invariants fuzzed | books exactly balanced (`vaultSurplus() == 0` and token balance equals liability); no cap ever breached |
| Runtime bytecode | **9,805 bytes** (EIP-170 limit 24,576) |
| Deployment gas | **2,909,943** |
| `executeAgentPayment` gas | median **126,770** |
| Deploy cost at 0.3 gwei | **~0.0009 tQDAY** |
| Fork rehearsal against live chain | deploy, readback and 20-check verifier: **20 passed, 0 failed** |

A note on gas, because the obvious estimate is wrong by 3.5×. This chain's base fee is 7 wei and
`eth_gasPrice` returns 1 gwei, which is the node's suggestion rather than a floor: a transaction
priced between 1 and 1000 wei is rejected only for insufficient funds, never as underpriced. Both the
deployment target and the dry run pin `--with-gas-price` to 0.3 gwei, so the broadcast costs about
0.0009 tQDAY instead of about 0.003.

## Deployment status

Stated plainly, because the distinction matters: **the contract is built, tested and rehearsed, and
has not yet been broadcast.** The deployer `0xE3cB64fCD7069D4be42895422dB6ACd72473262D` holds 0 tQDAY
and the testnet faucet has not funded it, so the pre-broadcast gate refuses and `make deploy` exits
before signing anything. The gate is not advisory: `make deploy` depends on it, and while the balance
is zero no transaction is built and no run record is written under `broadcast/`.

Every number above is from a local run or an Anvil fork of the live chain at its current head, and is
labelled as such in the repository. The live deployment section of `docs/DEPLOYMENT.md` is filled
only from a real broadcast receipt, and the three placeholders in this description are filled from
`broadcast/DeployAevumPayGuard.s.sol/44005/run-latest.json`.

## What is next

- Broadcast on funding, then publish the verifier output and the explorer link here.
- A client-side spend planner that calls the read-only `previewPayment` to predict a rejection before
  signing, so an agent fails locally instead of burning gas on a revert.
- Multi-recipient invoices with partial settlement against one `invoiceRef`.
- A withdrawal-queue variant for owners who want a timelock on top of the per-session caps.

## Built with

Solidity 0.8.24 (EVM `shanghai`), Foundry 1.10.1, QDay Aevum Testnet, `tUSD8`, Python 3.11 for the
key-generation helper. No external contract dependencies; the test mocks are in-tree.
