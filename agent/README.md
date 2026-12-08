# `agent/` — execution layer

Phase 1 contains only the wallet tooling. The spend client (session key, cap-aware payment
builder, on-chain audit readback) is built in a later phase, against contracts that exist.

## `wallet_generate.py`

```bash
python3 agent/wallet_generate.py           # create a deployer key if none exists
python3 agent/wallet_generate.py --force   # replace it (destructive — will strand funds)
```

What it does:

1. Refuses to run unless `.env` appears in `.gitignore`.
2. Calls `cast wallet new` (OS CSPRNG) and captures the keypair from a pipe.
3. Re-derives the address from the key as a self-check.
4. Writes `DEPLOYER_ADDRESS` + `DEPLOYER_PRIVATE_KEY` into `.env` atomically, mode `600`.
5. Prints **only** the public address and the next step.

What it never does: print, log, or pass the private key on a command line, and overwrite an
existing key without `--force`.

## Safety notes

- One `.env` per machine. Do not copy a funded `.env` into a repo, a chat, or a gist.
- If a key is ever pasted anywhere it does not belong, treat it as burned: generate a new wallet
  and re-fund from the faucet.
- Balances are checked with `make balances`, which reads only the public address.
