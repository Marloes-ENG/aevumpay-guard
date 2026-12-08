# ===========================================================================
# AevumPay Guard — QDay Aevum Builder Challenge #1
# Target network: QDay Aevum Testnet — chain ID 44005 — gas token tQDAY
#
# Everything live (testnet) goes through these targets so the endpoint and
# the chain ID are defined once, in .env. Nothing here touches a local fork
# unless you explicitly ask for it (make anvil / make anvil-down).
# ===========================================================================
SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

# Load local secrets if present. Never committed (.env is gitignored).
-include .env
export

# --- Defaults, so every target works even before `make env` ---------------
QDAY_NETWORK_NAME ?= QDay Aevum Testnet
QDAY_RPC_URL      ?= https://rpc-test.qday.info
QDAY_CHAIN_ID     ?= 44005
TUSD8_ADDRESS     ?= 0x456569838f1d43009A91ebA4263147Afd7233483
TUSD8_SYMBOL      ?= tUSD8
TUSD8_DECIMALS    ?= 6
export QDAY_NETWORK_NAME QDAY_RPC_URL QDAY_CHAIN_ID TUSD8_ADDRESS TUSD8_SYMBOL TUSD8_DECIMALS

PYTHON ?= python3
RPC    := $(QDAY_RPC_URL)

# Gas price we broadcast at, in wei. The node's eth_gasPrice suggestion on this
# chain is ~1 gwei (what the faucet relay happens to pay); the base fee is single
# -digit wei, so ~0.3 gwei is a large tip and a third of the suggested cost.
# Override per-invocation: make deploy QDAY_GAS_PRICE_WEI=1000000000
QDAY_GAS_PRICE_WEI ?= 300000000
export QDAY_GAS_PRICE_WEI
CONTRACTS := $(shell ls src/*.sol 2>/dev/null)

# ANSI
B := \033[1m
D := \033[0m
G := \033[32m
Y := \033[33m

.PHONY: help env wallet preflight network balances doctor build test fmt clean \
        anvil anvil-down check-tools version git-init status gate deploy deploy-sim \
        rehearse verify-live verify-source

help: ## Show every target
	@printf "$(B)AevumPay Guard$(D) — QDay Aevum Testnet (chain $(QDAY_CHAIN_ID))\n\n"
	@printf "$(Y)Setup$(D)\n"
	@printf "  make env        Create .env from .env.example (no secrets copied)\n"
	@printf "  make wallet     Generate a local deployer key into .env (never printed)\n"
	@printf "  make doctor     Check Foundry/python tooling and .env hygiene\n\n"
	@printf "$(Y)Network (live testnet)$(D)\n"
	@printf "  make preflight  Full live check: chain id, RPC, tUSD8 bytecode/decimals,\n"
	@printf "                  deployer balances. Writes docs/preflight-latest.txt\n"
	@printf "  make network    Quick chain id + latest block\n"
	@printf "  make balances   tQDAY and tUSD8 balance of DEPLOYER_ADDRESS\n\n"
	@printf "$(Y)Contracts$(D)\n"
	@printf "  make build      forge build\n"
	@printf "  make test       forge test -vvv\n"
	@printf "  make fmt        forge fmt (house style in foundry.toml)\n\n"
	@printf "$(Y)Deployment (Phase 3 — chain 44005 only)$(D)\n"
	@printf "  make gate       Pre-broadcast check: chain, tUSD8, deployer tQDAY.\n"
	@printf "                  Exits non-zero (and sends nothing) while tQDAY is 0\n"
	@printf "  make deploy-sim Simulate the deployment on the live testnet, send nothing\n"
	@printf "  make deploy     Broadcast the deployment (refuses while unfunded).\n"
	@printf "                  Gas price is pinned to QDAY_GAS_PRICE_WEI (0.3 gwei);\n"
	@printf "                  override with: make deploy QDAY_GAS_PRICE_WEI=100000000\n"
	@printf "  make verify-live  Read the vault back on chain: GUARD=0x...\n"
	@printf "  make verify-source  Publish the source to the explorer: GUARD=0x...\n\n"
	@printf "$(Y)Local only (never reported as live)$(D)\n"
	@printf "  make rehearse   Full deploy + verify against a fork of the live chain.\n"
	@printf "                  Sends nothing to the testnet and scrubs its artefacts.\n"
	@printf "  make anvil      Start a local Anvil node on 8545 (background log in /tmp)\n"
	@printf "  make anvil-down Stop it\n"
	@printf "  make clean      Remove out/, cache/, broadcast/\n"

# ---------------------------------------------------------------------------
# Setup
# ---------------------------------------------------------------------------
env: ## Create .env from .env.example if missing
	@if [ -f .env ]; then \
		echo "  .env already exists — left untouched."; \
	else \
		cp .env.example .env && chmod 600 .env && \
		echo "  Created .env from .env.example (mode 600)."; \
	fi
	@if grep -qxF '.env' .gitignore; then \
		echo "  .env is gitignored ✓"; \
	else \
		echo "  WARNING: .env is NOT in .gitignore — fix before proceeding."; exit 1; \
	fi

wallet: ## Generate a fresh deployer wallet into .env (key never printed)
	@$(PYTHON) agent/wallet_generate.py

doctor: check-tools ## Tooling + secret-hygiene check
	@printf "\n$(B)Environment$(D)\n"
	@for v in QDAY_RPC_URL QDAY_CHAIN_ID TUSD8_ADDRESS TUSD8_DECIMALS DEPLOYER_ADDRESS; do \
		printf "  %-20s %s\n" "$$v" "$${!v}"; \
	done
	@if [ -n "$(DEPLOYER_PRIVATE_KEY)" ]; then \
		printf "  %-20s %s\n" "DEPLOYER_PRIVATE_KEY" "<set in .env — not shown>"; \
	else \
		printf "  %-20s %s\n" "DEPLOYER_PRIVATE_KEY" "<unset — run: make wallet>"; \
	fi
	@printf "\n$(B)Hygiene$(D)\n"
	@git check-ignore -q .env 2>/dev/null && echo "  .env ignored by git ✓" || echo "  .env NOT ignored — fix .gitignore"
	@if [ -f .env ]; then \
		perm=$$(stat -c '%a' .env); \
		[ "$$perm" = "600" ] && echo "  .env mode 600 ✓" || echo "  .env mode $$perm — run: chmod 600 .env"; \
	fi

check-tools:
	@printf "$(B)Tools$(D)\n"
	@command -v forge >/dev/null && printf "  %-8s %s\n" forge "$$(forge --version | head -1)" || { echo "  forge MISSING — install Foundry: curl -L https://foundry.paradigm.xyz | bash && foundryup"; }
	@command -v cast  >/dev/null && printf "  %-8s %s\n" cast  "$$(cast --version  | head -1)"  || echo "  cast MISSING — install Foundry"
	@command -v anvil >/dev/null && printf "  %-8s %s\n" anvil "$$(anvil --version | head -1)" || echo "  anvil missing (only needed for local runs)"
	@command -v $(PYTHON) >/dev/null && printf "  %-8s %s\n" python "$(shell $(PYTHON) --version 2>&1)" || echo "  python3 MISSING"

version: ## Print foundry versions (pinned in docs)
	@forge --version; cast --version; anvil --version

# ---------------------------------------------------------------------------
# Live network checks
# ---------------------------------------------------------------------------
preflight: ## Full live Aevum Testnet preflight (writes docs/preflight-latest.txt)
	@bash ops/preflight.sh

network: ## Quick chain id + latest block
	@printf "  RPC        %s\n" "$(RPC)"
	@printf "  chainId    %s\n" "$$(cast chain-id --rpc-url $(RPC))"
	@printf "  block      %s\n" "$$(cast block-number --rpc-url $(RPC))"
	@printf "  gas price  %s wei\n" "$$(cast gas-price --rpc-url $(RPC))"

balances: ## tQDAY + tUSD8 balances of the deployer
	@if [ -z "$(DEPLOYER_ADDRESS)" ]; then echo "  No DEPLOYER_ADDRESS in .env — run: make wallet"; exit 1; fi
	@printf "  wallet     %s\n" "$(DEPLOYER_ADDRESS)"
	@printf "  tQDAY      %s\n" "$$(cast balance $(DEPLOYER_ADDRESS) --rpc-url $(RPC) --ether) tQDAY"
	@printf "  tUSD8      %s\n" "$$(cast call $(TUSD8_ADDRESS) 'balanceOf(address)(uint256)' $(DEPLOYER_ADDRESS) --rpc-url $(RPC) | awk '{print $$1/1000000}') tUSD8"

# ---------------------------------------------------------------------------
# Contracts (Phase 2)
# ---------------------------------------------------------------------------
build: ## forge build
	@if [ -z "$(CONTRACTS)" ]; then \
		echo "  No contracts in src/ yet — the schema and vault land in Phase 2."; \
		echo "  (Phase 1 is initialisation + network preflight only.)"; \
	else \
		forge build; \
	fi

test: ## forge test
	@if [ -z "$(CONTRACTS)" ]; then \
		echo "  No contracts in src/ yet — tests arrive with Phase 2."; \
	else \
		forge test -vvv; \
	fi

fmt: ## Format Solidity
	@forge fmt

clean: ## Remove build artefacts
	@rm -rf out cache broadcast
	@echo "  cleaned out/ cache/ broadcast/"

# ---------------------------------------------------------------------------
# Phase 3 — deployment. Every target here targets chain 44005 and nothing else;
# `make deploy` refuses to broadcast while the deployer holds 0 tQDAY, because it
# depends on `gate`. Use deploy-sim to rehearse against the testnet state.
# ---------------------------------------------------------------------------
gate: ## Pre-broadcast check: chain, tUSD8, deployer balances
	@bash ops/deploy-gate.sh

deploy-sim: gate ## Simulate the deployment against the testnet (sends nothing)
	@printf "  Simulating at the broadcast gas price (%s wei); nothing is sent.\n" "$(QDAY_GAS_PRICE_WEI)"
	@forge script script/DeployAevumPayGuard.s.sol:DeployAevumPayGuard --rpc-url $(RPC) --with-gas-price $(QDAY_GAS_PRICE_WEI)

deploy: gate ## Broadcast the deployment to QDay Aevum Testnet
	@printf "  Broadcasting on chain $(QDAY_CHAIN_ID) via $(RPC)\n"
	@printf "  Gas price pinned to %s wei (override: QDAY_GAS_PRICE_WEI)\n" "$(QDAY_GAS_PRICE_WEI)"
	@printf "  The key is read from .env inside the script — never on argv.\n"
	@forge script script/DeployAevumPayGuard.s.sol:DeployAevumPayGuard --rpc-url $(RPC) --broadcast --with-gas-price $(QDAY_GAS_PRICE_WEI) -vv
	@printf "\n  Tx hash / block: broadcast/DeployAevumPayGuard.s.sol/$(QDAY_CHAIN_ID)/run-latest.json\n"

verify-live: ## Read the deployed vault back on chain: make verify-live GUARD=0x...
	@if [ -z "$(GUARD)" ]; then printf "  Usage: make verify-live GUARD=0x<address>\n"; exit 1; fi
	@GUARD_ADDRESS=$(GUARD) forge script script/VerifyAevumPayGuard.s.sol:VerifyAevumPayGuard --rpc-url $(RPC) -vv

verify-source: check-guard ## Publish source to the explorer: make verify-source GUARD=0x...
	@forge verify-contract $(GUARD) src/AevumPayGuard.sol:AevumPayGuard \
		--chain $(QDAY_CHAIN_ID) \
		--verifier blockscout \
		--verifier-url $(if $(QDAY_VERIFIER_URL),$(QDAY_VERIFIER_URL),https://explorer-test.qday.info/api) \
		--constructor-args $$(cast abi-encode "c(address)" $(TUSD8_ADDRESS))

check-guard:
	@if [ -z "$(GUARD)" ]; then printf "  Usage: make verify-source GUARD=0x<address>\n"; exit 1; fi

# ---------------------------------------------------------------------------
# Local Anvil — explicitly local, never mixed into live records
# ---------------------------------------------------------------------------
rehearse: ## Full deploy + verify on a fork of the live chain (sends nothing)
	@bash ops/rehearse-local.sh

anvil: ## Start local Anvil on 127.0.0.1:8545
	@nohup anvil --host 127.0.0.1 --port 8545 --chain-id 31337 >/tmp/anvil.log 2>&1 & echo $$! > /tmp/anvil.pid
	@sleep 1; echo "  anvil on http://127.0.0.1:8545 (chain 31337 — LOCAL, not Aevum), log /tmp/anvil.log"

anvil-down: ## Stop local Anvil
	@[ -f /tmp/anvil.pid ] && kill $$(cat /tmp/anvil.pid) 2>/dev/null; rm -f /tmp/anvil.pid; echo "  anvil stopped"

git-init: ## Initialise the repo and confirm .env is untracked
	@git init -q 2>/dev/null || true
	@git add -A
	@if git ls-files --error-unmatch .env >/dev/null 2>&1; then \
		echo "  REFUSING: .env is staged. Fix .gitignore before committing."; exit 1; \
	else \
		echo "  .env is not tracked ✓"; \
	fi
