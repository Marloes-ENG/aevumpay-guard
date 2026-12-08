#!/usr/bin/env bash
# ===========================================================================
# AevumPay Guard — Phase 1 network preflight
# ---------------------------------------------------------------------------
# Verifies, against the LIVE QDay Aevum Testnet (no mocks, no local fork):
#   1. RPC reachable and eth_chainId == 44005
#   2. latest block height + timestamp (proves the chain is producing)
#   3. tUSD8 has bytecode at the documented address
#   4. tUSD8 answers decimals()/symbol()/name()/totalSupply() on-chain
#   5. whether tUSD8 is an upgradeable proxy (implementation()/admin())
#   6. deployer tQDAY + tUSD8 balances (faucet status)
#
# Exit code 0 = every check passed. Any FAIL sets a non-zero exit.
# A full copy of the run is written to docs/preflight-latest.txt (gitignored).
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

REPORT="${PREFLIGHT_REPORT:-docs/preflight-latest.txt}"
mkdir -p "$(dirname "$REPORT")"
: >"$REPORT"

FAILED=0
CHECKS=0
STARTED_UTC="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"

say()  { printf '%s\n' "$*" | tee -a "$REPORT"; }
hdr()  { say ""; say "$*"; }
pass() { CHECKS=$((CHECKS + 1)); printf '  [PASS] %s\n' "$*" | tee -a "$REPORT"; }
fail() { CHECKS=$((CHECKS + 1)); FAILED=$((FAILED + 1)); printf '  [FAIL] %s\n' "$*" | tee -a "$REPORT"; }
note() { printf '         %s\n' "$*" | tee -a "$REPORT"; }
skip() { printf '  [SKIP] %s\n' "$*" | tee -a "$REPORT"; }

# --- config (from .env if present, documented defaults otherwise) ----------
if [ -f .env ]; then
	# shellcheck disable=SC1091
	set -a; . ./.env; set +a
fi

RPC="${QDAY_RPC_URL:-https://rpc-test.qday.info}"
EXPECTED_CHAIN_ID="${QDAY_CHAIN_ID:-44005}"
TOKEN="${TUSD8_ADDRESS:-0x456569838f1d43009A91ebA4263147Afd7233483}"
EXPECTED_DECIMALS="${TUSD8_DECIMALS:-6}"
DEPLOYER="${DEPLOYER_ADDRESS:-}"

say "=========================================================================="
say " AevumPay Guard — network preflight (LIVE QDay Aevum Testnet)"
say "=========================================================================="
say " run started (UTC) : $STARTED_UTC"
say " rpc               : $RPC"
say " expected chainId  : $EXPECTED_CHAIN_ID"
say " tUSD8             : $TOKEN"
say " expected decimals : $EXPECTED_DECIMALS"

if ! command -v cast >/dev/null 2>&1; then
	say ""
	fail "cast not found on PATH — install Foundry first (curl -L https://foundry.paradigm.xyz | bash && foundryup)"
	say ""
	say "RESULT: cannot run — missing tooling"
	exit 127
fi

hdr "1. RPC connectivity and chain identity"
CHAIN_ID_RAW="$(cast chain-id --rpc-url "$RPC" 2>/dev/null)"
if [ -z "$CHAIN_ID_RAW" ]; then
	fail "RPC unreachable at $RPC (no response to eth_chainId)"
	CHAIN_ID_DEC=""
else
	if [ "$CHAIN_ID_RAW" = "$EXPECTED_CHAIN_ID" ]; then
		pass "eth_chainId == $CHAIN_ID_RAW (matches expected $EXPECTED_CHAIN_ID)"
	else
		fail "eth_chainId == $CHAIN_ID_RAW but expected $EXPECTED_CHAIN_ID — wrong network, do not deploy"
	fi
	CHAIN_ID_DEC="$CHAIN_ID_RAW"
fi

CLIENT_VERSION="$(cast rpc web3_clientVersion --rpc-url "$RPC" 2>/dev/null | tr -d '"')"
[ -n "$CLIENT_VERSION" ] && note "client      : $CLIENT_VERSION"

BLOCK_HEX="$(cast block-number --rpc-url "$RPC" 2>/dev/null)"
if [ -n "$BLOCK_HEX" ] && [ "$BLOCK_HEX" != "0" ]; then
	pass "chain is producing blocks — latest block $BLOCK_HEX"
	BLOCK_TS="$(cast block latest --rpc-url "$RPC" --field timestamp 2>/dev/null)"
	if [ -n "$BLOCK_TS" ]; then
		note "block time  : $(date -u -d "@$BLOCK_TS" +'%Y-%m-%dT%H:%M:%SZ') (unix $BLOCK_TS)"
	fi
else
	fail "could not read a non-zero block height"
fi

GAS_PRICE="$(cast gas-price --rpc-url "$RPC" 2>/dev/null)"
[ -n "$GAS_PRICE" ] && note "gas price   : $GAS_PRICE wei"

hdr "2. tUSD8 contract bytecode"
CODE_SIZE="$(cast codesize "$TOKEN" --rpc-url "$RPC" 2>/dev/null)"
case "$CODE_SIZE" in
	'' | *[!0-9]*)
		fail "could not read code size for $TOKEN"
		CODE_SIZE=0
		;;
esac
if [ "$CODE_SIZE" -gt 0 ] 2>/dev/null; then
	pass "bytecode present at $TOKEN — ${CODE_SIZE} bytes"
else
	fail "no bytecode at $TOKEN — wrong address or wrong network"
fi

hdr "3. tUSD8 on-chain metadata (eth_call, live state)"
DECIMALS="$(cast call "$TOKEN" 'decimals()(uint8)' --rpc-url "$RPC" 2>/dev/null | tr -d '[:space:]')"
if [ "$DECIMALS" = "$EXPECTED_DECIMALS" ]; then
	pass "decimals() == $DECIMALS (matches expected $EXPECTED_DECIMALS)"
else
	fail "decimals() == '${DECIMALS:-<no response>}', expected $EXPECTED_DECIMALS"
fi

SYMBOL="$(cast call "$TOKEN" 'symbol()(string)' --rpc-url "$RPC" 2>/dev/null | tr -d '"')"
if [ -n "$SYMBOL" ]; then
	pass "symbol() == \"$SYMBOL\""
else
	fail "symbol() returned nothing"
fi

NAME="$(cast call "$TOKEN" 'name()(string)' --rpc-url "$RPC" 2>/dev/null | tr -d '"')"
[ -n "$NAME" ] && note "name()      : \"$NAME\""

SUPPLY="$(cast call "$TOKEN" 'totalSupply()(uint256)' --rpc-url "$RPC" 2>/dev/null | awk '{print $1}')"
if [ -n "$SUPPLY" ] && [ "$SUPPLY" != "0" ]; then
	HUMAN="$(python3 -c "print(f'{$SUPPLY/10**${DECIMALS:-6}:,.6f}'.rstrip('0').rstrip('.'))" 2>/dev/null)"
	note "totalSupply : ${SUPPLY} base units (~${HUMAN:-?} ${SYMBOL:-tUSD8})"
else
	note "totalSupply : ${SUPPLY:-<no response>}"
fi

hdr "4. tUSD8 proxy surface (upgradeability matters for integration)"
IMPL="$(cast call "$TOKEN" 'implementation()(address)' --rpc-url "$RPC" 2>/dev/null | tr -d '[:space:]')"
if [ -n "$IMPL" ] && [ "${IMPL#0x0000000000000000000000000000000000000000}" != "$IMPL" ]; then
	note "implementation() : none set"
elif [ -n "$IMPL" ]; then
	pass "upgradeable proxy — implementation() == $IMPL"
	IMPL_SIZE="$(cast codesize "$IMPL" --rpc-url "$RPC" 2>/dev/null)"
	[ -n "$IMPL_SIZE" ] && note "implementation bytecode : $IMPL_SIZE bytes"
else
	note "implementation() : not exposed (treat as a plain, non-proxy ERC-20)"
fi
ADMIN="$(cast call "$TOKEN" 'admin()(address)' --rpc-url "$RPC" 2>/dev/null | tr -d '[:space:]')"
[ -n "$ADMIN" ] && note "admin()          : $ADMIN"

hdr "5. Deployer wallet funding status"
if [ -z "$DEPLOYER" ]; then
	skip "no DEPLOYER_ADDRESS in .env — run 'make wallet' then re-run"
else
	note "address     : $DEPLOYER"
	BAL_WEI="$(cast balance "$DEPLOYER" --rpc-url "$RPC" 2>/dev/null)"
	if [ -n "$BAL_WEI" ]; then
		BAL_ETH="$(cast to-unit "$BAL_WEI" ether 2>/dev/null)"
		if [ "$BAL_WEI" = "0" ]; then
			skip "tQDAY balance 0 — fund from the faucet, then re-run (nothing can be deployed yet)"
		else
			pass "tQDAY balance ${BAL_ETH:-$BAL_WEI} (gas available)"
		fi
	fi
	TOK_BAL="$(cast call "$TOKEN" 'balanceOf(address)(uint256)' "$DEPLOYER" --rpc-url "$RPC" 2>/dev/null | awk '{print $1}')"
	if [ -n "$TOK_BAL" ]; then
		TOK_HUMAN="$(python3 -c "print(f'{$TOK_BAL/10**${DECIMALS:-6}:,.6f}'.rstrip('0').rstrip('.'))" 2>/dev/null)"
		if [ "$TOK_BAL" = "0" ]; then
			skip "tUSD8 balance 0 — request test tUSD8 from the faucet before Phase 2 deployment"
		else
			pass "tUSD8 balance ${TOK_HUMAN:-$TOK_BAL} (can be spent against)"
		fi
	fi
fi

hdr "TOOLING"
note "forge : $(forge --version 2>/dev/null | head -1)"
note "cast  : $(cast --version 2>/dev/null | head -1)"
note "python: $(python3 --version 2>&1)"

say ""
say "--------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
	say "RESULT: PASS — ${CHECKS} checks, 0 failures (live Aevum Testnet, chain ${CHAIN_ID_DEC:-?})"
else
	say "RESULT: FAIL — ${CHECKS} checks, ${FAILED} failure(s). Do not proceed to a live deployment."
fi
say "snapshot written to: $REPORT"
say "--------------------------------------------------------------------------"

[ "$FAILED" -eq 0 ] || exit 1
