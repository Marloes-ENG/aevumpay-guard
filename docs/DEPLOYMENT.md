# Deployment record — AevumPay Guard

**Status: NOT DEPLOYED. Phase 3 is blocked at the funding gate.**
Last updated 2026-12-07 18:44 UTC.

The deployment and verification scripts are written, build cleanly, and have been executed
end-to-end against a local fork of the live chain (see "Local rehearsal" below). No transaction
has been sent to QDay Aevum Testnet: the deployer holds 0 tQDAY, so the gate stops the run
before anything is signed.

**The only thing between this and a live deployment is gas in the deployer account.** Every other
readiness item is checked and green — see section 8.

---

## 1. Live deployment

Nothing here yet. **This section must only ever contain a real broadcast to the public testnet.**
Do not paste a local or Anvil address into it.

| Field | Value |
|---|---|
| Status | not deployed |
| Contract address | — |
| Deployment tx hash | — |
| Block | — |
| Deployer / guardian | — |
| Constructor argument (tUSD8) | — |
| Gas used | — |
| Explorer contract page | — |
| Explorer tx page | — |
| Source verified on explorer | — |

When it lands, fill it from two sources that must agree: `broadcast/DeployAevumPayGuard.s.sol/44005/run-latest.json`
(the broadcast receipt) and the explorer pages (an independent index of the same tx). If the tx hash
does not resolve on the explorer, it is not a live deployment and must not be recorded as one.

## 2. Target network (read live, 2026-12-07 18:43 UTC)

| Field | Value |
|---|---|
| Network | QDay Aevum Testnet |
| RPC | `https://rpc-test.qday.info` |
| Chain ID | `44005` |
| Gas token | tQDAY (18 decimals) |
| Base fee | 7 wei (not the gas price — see below) |
| Node's suggested gas price | 1,000,000,000 wei (1 gwei) |
| Gas price we broadcast at | 300,000,000 wei (0.3 gwei), pinned by `QDAY_GAS_PRICE_WEI` |
| Block at gate | 5133326 |
| Stablecoin | tUSD8 `0x456569838f1d43009A91ebA4263147Afd7233483` |
| tUSD8 symbol / decimals | tUSD8 / 6 |
| tUSD8 bytecode | 1496 bytes (upgradeable proxy) — re-read live 2026-12-07 |
| Explorer | `https://explorer-test.qday.info` (Blockscout API v2 responds) |
| Constructor argument | the tUSD8 address above — the vault snapshots its decimals at deploy and reverts unless they are 6 |

**Why the gas price is pinned rather than suggested.** `eth_gasPrice` on this node returns 1 gwei
because that is roughly what the faucet relay pays, not because the chain requires it. The base fee
is 7 wei and the blocks are otherwise empty. Forge would otherwise price the deploy at the
suggestion and cost three times what it needs to. `make deploy` therefore passes
`--with-gas-price $(QDAY_GAS_PRICE_WEI)`, and the gate prints the floor, the planned price and the
suggested-price ceiling side by side so no single figure can be read as "the cost".

## 3. Deployer

| Field | Value |
|---|---|
| Address | `0xE3cB64fCD7069D4be42895422dB6ACd72473262D` |
| tQDAY balance at gate | 0 |
| tUSD8 balance at gate | 0 |
| Nonce on testnet | 0 — no transaction has ever been sent from this account |
| Key location | `.env` only (mode 600, gitignored). Never printed, never passed on a command line |

The vault needs **no tUSD8 at deploy time**. The deployer needs only gas. At the pinned broadcast
price of 0.3 gwei the creation costs about **0.0009 tQDAY** (2,909,943 gas measured in a fork
rehearsal, against a 3,000,000 gas estimate in the gate). At the node's 1 gwei suggestion the same
deploy costs about 0.003 tQDAY. Fund ~0.001 and the deploy lands at the planned price; see section 7.0
for the full cost table. For deposit tests later the deployer will separately need tUSD8.

### 3.1 Funding routes (checked live, 2026-12-06 18:38–18:45 UTC)

Nothing was broadcast. What was established, in the order it was checked:

- **Web faucet `https://faucet.qday.info` cannot fund this address as it stands.**
  - The page requires a connected browser wallet before it shows the recipient field.
  - It pays the gas itself through a relay: `POST /gasapi/claim {address, captchaToken} -> {hash}`,
    plus `/gasapi/getGas` and `/gasapi/eligibility?address=`. Probed with a dummy token it answers
    `{"error":"captcha verification failed"}`, so the only gate on that call is a Cloudflare
    Turnstile token.
  - Eligibility is a **mainnet-balance check on the recipient**. `/gasapi/eligibility` returns
    `eligible:false` for the deployer. The faucet's FAQ: *"the recipient must hold a small amount on
    Ethereum mainnet — about 0.0001 ETH, or 1 USDT, or 1 USDC (any one)."* Cross-checked: addresses
    holding ETH on mainnet return `eligible:true, via:"eth"`; the deployer holds 0 ETH there.
- **Three different faucet contracts appear in QDay's own material.** The one the faucet page links,
  `0x33d19Bde2e1798c13808f17BfBa1780b28e4bACC`, is live (`paused()=false`, 5 tQDAY per claim, 24 h
  cooldown) but **holds 0 tQDAY** — its last payout was 2026-12-01 08:51 UTC, so a claim today would
  likely revert `faucetEmpty` until QDay refills it. `0xE5074CBbd046AFb491EB8692abD6cF7ECCC6dEE5`
  (official-links page) is `paused()=true` and empty. `0x73bd8b41…6C81` (front-end default) has no code.
- **tUSD8 is not an on-chain claim.** `/api/tusd8/status` answers `401 Sign in with your Trellis email
  to continue`; the flow is email code → verify → claim, 1 tUSD8, same-origin only.
- **The documented route for challenge participants is the Discord bot.** Starter kit README and the
  challenge FAQ: join the QDay Discord, react ✅ in `#verify`, then `/faucet <address>` in `#faucet`
  → **1 tQDAY + 5 tUSD8**, once per account and per address, no mainnet balance needed. Not verified
  from here: it needs a verified Discord account.

**Where the funding request stands (2026-12-07).** A `/faucet 0xE3cB64fCD7069D4be42895422dB6ACd72473262D`
request was posted in the QDay Discord `#faucet` channel at 2026-12-06 19:50 UTC and has not been
answered. The balance has been re-read six times since — at blocks 5,098,830, 5,098,886, 5,133,054,
5,133,176, 5,133,326 and 5,133,395 — and is still 0 tQDAY. The nonce is still 0, so this address has
never sent a transaction. QDay Finance only serves chains 44001–44003, and the official
web faucet requires a mainnet balance this address does not have.

Next step: re-request in Discord `#faucet`, then `make gate`. Fallback: send ~0.0001 ETH (or
1 USDT/USDC) on Ethereum mainnet to the deployer and claim through the web faucet relay.

## 4. Scripts

| File | Purpose |
|---|---|
| `script/DeployAevumPayGuard.s.sol` | Deploys the vault on chain 44005 with tUSD8 as the constructor argument, then reads the new contract back and asserts its wiring |
| `script/VerifyAevumPayGuard.s.sol` | Read-only live verifier: 20 checks against a deployed address, exits non-zero on any failure |
| `ops/deploy-gate.sh` | Pre-broadcast gate: chain, tUSD8 code/decimals, deployer tQDAY balance. Exit 0 ready, 1 blocked, 2 environment problem. Writes `docs/deployment-gate.txt` |

Commands:

```bash
make gate                        # read-only pre-broadcast check
make deploy-sim                  # simulate against the live testnet, send nothing
make deploy                      # broadcasts; refuses while the gate fails
make verify-live GUARD=0x...     # 20 read-only checks on the deployed vault
make verify-source GUARD=0x...   # publish the source to the Blockscout explorer
```

Guards in the deploy script, all before anything is signed: chain must be 44005 (no override exists);
`TUSD8_ADDRESS` must have code and report 6 decimals; the key in `.env` must match `DEPLOYER_ADDRESS`;
the deployer must hold gas. The key is read inside the script with `vm.envUint` and handed to
`vm.startBroadcast(uint256)`, so it never reaches argv, `ps` or a log.

## 5. Gate result — 2026-12-07 18:43:06 UTC

```
rpc                      https://rpc-test.qday.info
chain id                 44005
block                    5133326
base fee                 7 wei
node suggestion          1000000000 wei
planned gas price        300000000 wei
tUSD8 decimals           6
deployer                 0xE3cB64fCD7069D4be42895422dB6ACd72473262D
tQDAY (wei)              0
tUSD8 (base units)       0
creation cost (min)      ~0.000000000024 tQDAY (3000000 gas @ 8 wei, base fee + 1)
creation cost (planned)  ~0.000900000000 tQDAY (3000000 gas @ 300000000 wei)
creation cost (ceiling)  ~0.003000000000 tQDAY (3000000 gas @ 1000000000 wei)
VERDICT: BLOCKED — no transaction was sent.
```

`make deploy` runs the same gate and stops with `make: *** [Makefile:161: gate] Error 1`. No
`broadcast/` directory was created, which is the mechanical proof that nothing was signed.

## 6. Local rehearsal — NOT a deployment

Recorded separately on purpose. This was an Anvil fork of the live chain (first run at block 5047095,
latest at 5133357) on `http://127.0.0.1:8545`, with the deployer's gas balance set **on the fork
only**. Nothing here
exists on QDay Aevum Testnet, the address below resolves to no code on the live chain, and the
rehearsal artefacts (`broadcast/`, `cache/`) were deleted afterwards because `cache/` caches the
script's environment.

| Field | Value |
|---|---|
| Node | local Anvil fork of `https://rpc-test.qday.info`, `--chain-id 44005`, `--hardfork shanghai` |
| Fork block | 5133357 (rehearsal 2026-12-07 18:47 UTC; earlier runs: 5132968, 5047095) |
| Deployed address (LOCAL ONLY) | `0xC8Fe6251E36f57Ed118a71F8Ed833884b4CC0497` |
| Runtime code size | 9,805 bytes — identical to the build artefact |
| Gas used by the deploy | 2,909,943 |
| Deploy script readback | stablecoin, decimals 6, guardian = deployer, unpaused, zero liability — all matched |
| Verifier | 20 checks run, 20 passed, 0 failed — re-run clean at 18:47 UTC 2026-12-07 |

Post-rehearsal check on the live chain: deployer nonce 0, tQDAY 0, and `cast code` at the rehearsal
address returned `0x`. The fork could not have leaked a transaction to the testnet.

**The rehearsal is now one command: `make rehearse`.** It runs `ops/rehearse-local.sh`, which starts
the fork, funds the deployer *on the fork only*, runs the real `DeployAevumPayGuard` script and the
real `VerifyAevumPayGuard` verifier against it, then deletes the fork's artefacts from
`broadcast/DeployAevumPayGuard.s.sol/44005/` and `cache/` — the same directories a live deploy writes
to. Without that scrub a rehearsal receipt could sit where a live record is expected and be mistaken
for one. The target refuses to run if the process it would start is already listening on the fork
port, and it never touches the public RPC beyond reading state.

## 7. When the deployer is funded — the broadcast runbook

Nothing below needs editing when the funds land. Run it in order, top to bottom, and stop at the
first step that does not produce the expected result. Every expectation is stated so a run can be
judged without re-reading the scripts.

### 7.0 Cost you are planning against

| Scenario | Gas price | Creation cost (3,000,000 gas ceiling) |
|---|---|---|
| Absolute floor | 8 wei (base fee + 1) | ~0.000000000024 tQDAY |
| **Planned (default)** | **0.3 gwei** | **~0.0009 tQDAY** |
| Node suggestion (ceiling) | 1 gwei | ~0.003 tQDAY |

Measured gas used in the fork rehearsal: **2,909,943**, against a 3,000,000 ceiling in the gate.
Budget 0.001 tQDAY and the deploy still lands even if the whole 3,000,000 is consumed at the planned
price. Do not fund more than ~0.01 for this step; the deployer is also the vault guardian and holds
no treasury role.

### 7.1 Step 0 — confirm the funding actually arrived

```
make balances
```

Expected: `tQDAY` non-zero and at least `0.0009`. Anything below `0.000000000024` is not fundable at
any price. If it is between the floor and the plan, skip 7.2's default and use the dust path in 7.5.

`tUSD8` is **not** needed to deploy. The vault takes the token as a constructor argument and holds no
balance at deploy, so a zero tUSD8 balance is fine. tUSD8 only matters when someone deposits later.

### 7.2 Step 1 — gate

```
make gate
```

Must print, in this order, all three cost rows and:

```
VERDICT: READY
```

and exit 0. Read the four network rows before trusting the verdict:

- `chain id` **must** be `44005`. Any other value and the script refuses; there is no override.
- `base fee` should still be single-digit or low-double-digit wei. If it has jumped into the
  hundreds of wei or more, the cost table is stale — lower `QDAY_GAS_PRICE_WEI` accordingly (7.5).
- `tUSD8 decimals` **must** be `6`. Any other value means the deploy script will revert by design.
- `tUSD8 bytecode` must be a non-zero hex length (currently 2,994 hex chars / 1,496 bytes).

`docs/deployment-gate.txt` is overwritten by this run; commit it afterwards as the evidence for the
block the deploy went out at.

### 7.3 Step 2 — dry run against live state

```
make deploy-sim
```

This runs the real script with the real key against the live chain and **sends nothing**. Expected:
a gas estimate near the rehearsal figure (~2.9M), no revert, and no new entry under
`broadcast/`. If this step reverts, do not proceed to 7.4 — the failure is in the script or in the
live state, not in the funding.

### 7.4 Step 3 — broadcast

```
make deploy
```

The target depends on the gate, so it cannot broadcast while unfunded. It passes
`--with-gas-price $(QDAY_GAS_PRICE_WEI)` (default `300000000`, i.e. 0.3 gwei). The key is read from
`.env` inside the script with `vm.envUint` and handed straight to `vm.startBroadcast(uint256)` — never
on argv, never in `ps`, never logged.

The script's own guards run **before** anything is signed, in this order:

1. `block.chainid == 44005`
2. tUSD8 address has code and reports `decimals() == 6`
3. the key's derived address equals `DEPLOYER_ADDRESS` in the environment
4. the balance covers `3,000,000 gas * tx.gasprice`, otherwise it reverts `DeployerUnfunded`

Expected on success: one transaction, contract address printed by forge, and
`broadcast/DeployAevumPayGuard.s.sol/44005/run-latest.json` written.

Capture from the run and from that JSON, before doing anything else:

- contract address
- tx hash
- block number
- gas used (the fee actually paid is `gas used * 0.3 gwei`)

### 7.5 If the balance is dust, below the planned cost

Say 0.0002 tQDAY. The deploy is still possible — the base fee is 7 wei. Re-run with a lower pinned
price:

```
make deploy QDAY_GAS_PRICE_WEI=100000000      # 0.1 gwei -> ~0.0003 tQDAY
make deploy QDAY_GAS_PRICE_WEI=30000000       # 0.03 gwei -> ~0.00009 tQDAY
```

Never go below `base fee + 1 wei` per gas. The gate's `creation cost (min)` row is that absolute
floor; if the balance is under it, the deploy is impossible at any price and the work waits for a
faucet.

### 7.6 Step 4 — verify the deployed contract (on chain, no explorer needed)

```
make verify-live GUARD=<address>
```

20 read-only checks, exits non-zero on any failure. Expected: all 20 pass, and the reported token
address, decimals (6) and guardian match what you just deployed. This is the real acceptance test —
it reads state from the RPC, not from the explorer.

The verifier runs 20 checks when `DEPLOYER_ADDRESS` is set in `.env` (the normal case) and 19 when it
is not, because the "guardian is the recorded deployer" comparison is only made when there is a
recorded deployer to compare against. `make verify-live` sources `.env`, so you should see 20.

**If any check fails, the deployment is not finished.** Do not record it in section 1 as a success,
do not start Phase 4, and do not "fix" it by redeploying to a second address before understanding
the first: read the failing check's message, which names the field it read and the value it expected.

### 7.7 Step 5 — publish source (best effort)

```
make verify-source GUARD=<address>
```

Blockscout is live but the starter kit notes its verifier was broken. If this fails, record the
deployment anyway with **"source not verified"**. The contract is deployed and checkable on chain
either way; only the explorer's source display is missing. Do not treat this as a blocker.

### 7.8 Step 6 — write the record

Fill **section 1** of this file from the broadcast receipt **and** the explorer pages, which must
agree. If the tx hash does not resolve on `explorer-test.qday.info`, it is not a live deployment and
must not be recorded as one — that rule has not changed and does not bend because a tx hash exists in
`run-latest.json`.

Also update `Last updated` at the top and change the status line from
`NOT DEPLOYED. Phase 3 is blocked at the funding gate.` to the deployed state with the block and
address. Only then does Phase 4 become available.

### 7.9 Abort conditions — stop and report rather than retry

- `make gate` exits non-zero for any reason other than the balance: investigate that reason.
- `chain id` is not 44005.
- `tUSD8 decimals` is not 6.
- `make deploy-sim` reverts.
- The broadcast returns a revert. A revert costs gas but no vault exists; do not re-broadcast with a
  different gas price blindly — read the revert reason first.
- `make verify-live` fails after a successful broadcast.

Nothing in this runbook is safe to run twice "just to be sure". A second `make deploy` with the same
key in the same nonce window can produce a second contract; the address you record must be the one
`verify-live` passed against.

Local and live records never mix: section 1 is live only, section 6 is local only, and
`make rehearse` scrubs its own artefacts precisely so a rehearsal can never fill this gap.

## 8. Readiness checklist (2026-12-07 18:47 UTC)

Each row was verified by running the thing, not by reading the code.

| # | Item | How it was checked | Result |
|---|---|---|---|
| 1 | Contract builds | `forge build` | clean, Solc 0.8.24 |
| 2 | Unit + fuzz + invariant tests | `forge test` | 76 passed, 0 failed |
| 3 | Runtime size under EIP-170 | `forge build --sizes` | 9,805 B of 24,576 |
| 4 | Deploy script executes end to end | `make rehearse` on a live fork | deployed, readback matched |
| 5 | Verifier passes on a real deployment | `make verify-live` on the fork contract | 20/20 |
| 6 | Chain guard holds | script hard-requires `block.chainid == 44005` | no override exists |
| 7 | Token guard holds | tUSD8 has code, reports 6 decimals | 2,994 hex chars, decimals 6 |
| 8 | Key never touches argv | `vm.envUint` → `vm.startBroadcast(uint256)` | no `--private-key` anywhere |
| 9 | Key matches recorded address | script compares derived address to `DEPLOYER_ADDRESS` | matches |
| 10 | Gate stops an unfunded run | `make gate` with 0 balance | exit 1, nothing signed |
| 11 | No artefact can be mistaken for live | rehearsal scrubs `broadcast/` + `cache/` | `broadcast/` empty after |
| 12 | Deployer has never transacted | `cast nonce` | 0 |
| 13 | Gas cost stated three ways | gate output | floor / planned / ceiling |
| 14 | Broadcast priced deliberately | `--with-gas-price` pinned to 0.3 gwei | not the 1 gwei suggestion |
| 15 | **Deployer funded** | `cast balance` at block 5,133,395 | **0 tQDAY — BLOCKED** |

Row 15 is the whole gap. Rows 1–14 were re-run for this audit and all passed.
