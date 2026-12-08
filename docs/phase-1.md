# Phase 1 — Project Initialization & Network Preflight

**Project:** AevumPay Guard — agentic `tUSD8` payment & allowance vault
**Network:** QDay Aevum Testnet (live), chain ID `44005`
**Completed:** Sunday 6 December 2026, 18:07 UTC
**Status:** Phase 1 complete. No contract source written — `src/`, `test/` and `script/` are intentionally empty until Phase 2 is signed off.

Every value in this document was read from the live Aevum Testnet over JSON-RPC during the run
recorded below. Nothing here is copied from documentation, simulated, or produced by a local fork.

---

## 1. Repository

```
aevumpay-guard/
├── Makefile               # all live checks run through here; endpoint defined once, in .env
├── foundry.toml           # solc 0.8.24, evm_version shanghai, optimizer on, rpc from env
├── .env.example           # documented template (no secrets) — copy to .env
├── .gitignore             # excludes .env, out/, cache/, broadcast/, lib/, python noise
├── README.md              # overview + quickstart
├── src/                   # (phase 2) contracts
├── test/                  # (phase 2) forge tests
├── script/                # (phase 2) deploy scripts
├── agent/                 # execution layer — wallet tooling now, spend client later
│   ├── wallet_generate.py
│   └── README.md
├── ops/
│   └── preflight.sh       # the live network verification used for this report
└── docs/
    ├── phase-1.md         # this report (tracked)
    └── preflight-latest.txt  # raw run output (gitignored — regenerate with `make preflight`)
```

Initial commit: `Phase 1: Foundry project init, Aevum Testnet preflight, local wallet tooling`.
`.env` is confirmed untracked; the tracked tree contains only `.env.example`.

## 2. Toolchain

| Tool | Version |
|---|---|
| forge | 1.10.1 (`7c15a1dd0c`, 2026-11-26) |
| cast | 1.10.1 |
| anvil | 1.10.1 |
| python3 | 3.11.2 |
| solc (pinned) | 0.8.24 |

## 3. Live network verification

Run: `make preflight` — started **2026-12-06T18:07:54Z**, exit code 0, 6 checks, 0 failures.

| Check | Result | Value |
|---|---|---|
| RPC reachable | PASS | `https://rpc-test.qday.info` |
| `eth_chainId` | PASS | `44005` (must equal expected `44005`) |
| Client | — | `cdk-erigon/2.0-qday-v2.61.19-validium-…` (go1.21.5) |
| Block production | PASS | latest block `5045993` at `2026-12-06T18:07:53Z` |
| Gas price | — | `1000000000` wei (1 gwei) |
| tUSD8 bytecode | PASS | `1496` bytes at `0x456569838f1d43009A91ebA4263147Afd7233483` |

Block height `5045962` at `18:07:22Z` and `5045993` at `18:07:53Z` on the previous run — the chain
is producing roughly one block per second, so the endpoint is genuinely live.

## 4. tUSD8 on-chain reads

| Call | Result |
|---|---|
| `decimals()` | `6` (matches expected `6`) |
| `symbol()` | `"tUSD8"` |
| `name()` | `"tUSD8"` |
| `totalSupply()` | `3227400000000` base units = **3,227,400 tUSD8** |

### Finding: tUSD8 is an upgradeable proxy, not a flat ERC-20

The 1496-byte contract at the tUSD8 address is a proxy. It answers:

| Call | Value |
|---|---|
| `implementation()` | `0xD6bE708F41b07b2F4A7B48889b8e16626e317597` (19,824 bytes of logic) |
| `admin()` | `0x6032E6e660d5C05846B7F305F8A186fA59C6fb88` |

Consequences for Phase 2 and beyond:

1. The token's logic can be upgraded by its admin, so the vault must not cache assumptions about
   behaviour beyond the ERC-20 interface (no `balanceOf`-based accounting tricks, no reliance on
   non-standard hooks).
2. Token accounting must be in 6-decimal base units; all caps in the contract are expressed in
   base units and the client must never mix `tQDAY` (18 decimals) with `tUSD8` (6 decimals).
3. Anything verified on the explorer should verify against the implementation, not the proxy.
4. The proxy is a shared, live dependency. Behaviour that changes under us is possible, which is
   another reason the vault needs its own hard caps rather than trusting the token.

## 5. Deployer wallet

| | |
|---|---|
| Address | `0xE3cB64fCD7069D4be42895422dB6ACd72473262D` |
| tQDAY balance | `0` — **needs faucet funding** |
| tUSD8 balance | `0` — **needs faucet tokens** |
| Key location | `.env` only, mode `600`, gitignored |

How it was produced: `make wallet` → `agent/wallet_generate.py` → `cast wallet new` (OS CSPRNG).
The key was captured from a pipe, written straight into `.env`, and never printed, logged, passed
on a command line, or committed.

**Address/key consistency was independently verified** by deriving the address from the stored key
with `eth-account`: derived `0xE3cB64fCD7069D4be42895422dB6ACd72473262D` == address in `.env`. A
search of the whole repo for the key string returns nothing outside `.env`.

> Verifying the match matters before funding: a mismatched pair would send faucet funds to an
> address nobody controls. Re-run that check any time a wallet is generated on a new machine.

## 6. Reproducing this report

```bash
make env          # .env from .env.example, mode 600
make wallet       # generate a deployer key (never printed); skipped if one exists
make doctor       # tooling, .env mode, gitignore hygiene
make preflight    # the checks in sections 3–5; writes docs/preflight-latest.txt
make balances     # tQDAY + tUSD8 balance of the deployer
make network      # quick chainId + head + gas price
```

`make preflight` exits non-zero on any failure, so it can gate a deploy later.

## 7. Local vs live separation

- Live checks always hit `QDAY_RPC_URL` from `.env` (Aevum Testnet, chain `44005`).
- `make anvil` starts a local node on **chain `31337`**, logging to `/tmp/anvil.log`; its artefacts
  land in `broadcast/31337/`, which is gitignored. No local run may ever be written into a testnet
  record — this document contains no local data at all.
- `docs/preflight-latest.txt` is gitignored because it goes stale within seconds; this report is
  the curated snapshot.

## 8. Open items before Phase 2

1. **Fund the deployer.** `tQDAY` for gas from <https://faucet.qday.info>, and test `tUSD8` for the
   spend tests. Both balances are currently `0`, so nothing can be deployed or exercised yet.
2. **Faucet tUSD8 route.** The Aevum faucet documents `tQDAY`; the `tUSD8` test-token route may
   need a different page or a token request. Worth confirming before Phase 2 needs it.
3. **Explorer verification key.** `QDAY_VERIFIER_API_KEY` is empty in `.env.example`. If
   `forge verify-contract` requires a key on `explorer-test.qday.info`, add one before deploying.

## 9. What Phase 1 explicitly did not do

- No contracts, no tests, no deploy scripts — `src/`, `test/`, `script/` hold only `.gitkeep`.
- No deployment of any kind, and no transaction was broadcast. The only network traffic was
  read-only JSON-RPC.
- No allowance/cap logic chosen, no storage layout, no token flow assumptions beyond the ERC-20
  interface reads above.
