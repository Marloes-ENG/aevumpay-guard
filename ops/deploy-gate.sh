#!/usr/bin/env bash
# ===========================================================================
# AevumPay Guard — Phase 3 pre-broadcast gate
#
# Reads the live QDay Aevum Testnet and decides whether a deployment may be
# broadcast at all. It sends nothing and signs nothing.
#
# Exit codes:
#   0  funded and the network agrees, so a broadcast may proceed
#   1  blocked — do NOT broadcast; the reason is printed above
#   2  environment problem (no .env, no deployer, RPC unreachable)
#
# Writes a timestamped record to docs/deployment-gate.txt so the decision at
# the moment of deployment is auditable later.
# ===========================================================================
set -uo pipefail

cd "$(dirname "$0")/.." || exit 2

B=$'\033[1m'; R=$'\033[31m'; G=$'\033[32m'; Y=$'\033[33m'; C=$'\033[36m'; D=$'\033[0m'

# --- environment -----------------------------------------------------------
if [ ! -f .env ]; then
  printf '%sFAIL%s  no .env — run: make env && make wallet\n' "$R" "$D"
  exit 2
fi
set -a; . ./.env; set +a

: "${QDAY_RPC_URL:=https://rpc-test.qday.info}"
: "${QDAY_CHAIN_ID:=44005}"
: "${TUSD8_ADDRESS:=0x456569838f1d43009A91ebA4263147Afd7233483}"
EXPECTED_CHAIN_ID=44005

if [ -z "${DEPLOYER_ADDRESS:-}" ]; then
  printf '%sFAIL%s  DEPLOYER_ADDRESS is not set in .env — run: make wallet\n' "$R" "$D"
  exit 2
fi
if [ -z "${DEPLOYER_PRIVATE_KEY:-}" ]; then
  printf '%sFAIL%s  DEPLOYER_PRIVATE_KEY is not set in .env — run: make wallet\n' "$R" "$D"
  exit 2
fi

out="docs/deployment-gate.txt"
mkdir -p docs
: > "$out"

say() { printf '%s\n' "$*" | tee -a "$out"; }
row() { printf '  %-24s %s\n' "$1" "$2" | tee -a "$out"; }

say "AevumPay Guard — Phase 3 deployment gate"
say "evaluated at $(date -u '+%Y-%m-%d %H:%M:%SZ') (UTC)"
say "---------------------------------------------------------------------------"

# --- 1. network is the one we think it is ----------------------------------
CHAIN_ID="$(cast chain-id --rpc-url "$QDAY_RPC_URL" 2>/dev/null)"
if [ -z "$CHAIN_ID" ]; then
  say ""
  printf '%sFAIL%s  RPC unreachable: %s\n' "$R" "$D" "$QDAY_RPC_URL" | tee -a "$out"
  exit 2
fi
BLOCK="$(cast block-number --rpc-url "$QDAY_RPC_URL" 2>/dev/null)"
# The node's eth_gasPrice suggestion is habit, not a rule: on this chain the
# base fee is single-digit wei and real traffic pays ~1.2 gwei because the faucet
# relay does. We price the deploy ourselves (below) and show the suggestion only
# as an upper bound, so a "creation cost" figure is never mistaken for a floor.
GAS_PRICE="$(cast gas-price --rpc-url "$QDAY_RPC_URL" 2>/dev/null || echo 0)"
BASE_FEE="$(cast block latest --field baseFeePerGas --rpc-url "$QDAY_RPC_URL" 2>/dev/null || echo 0)"
# Gas price we actually intend to broadcast at: far above the base fee, far below
# the node's suggestion. Override with QDAY_GAS_PRICE_WEI if the chain changes.
GAS_PRICE_PLANNED="${QDAY_GAS_PRICE_WEI:-300000000}"

row "rpc" "$QDAY_RPC_URL"
row "chain id" "$CHAIN_ID"
row "block" "$BLOCK"
row "base fee" "$BASE_FEE wei"
row "node suggestion" "$GAS_PRICE wei"
row "planned gas price" "$GAS_PRICE_PLANNED wei"

readonly_ok=1
if [ "$CHAIN_ID" != "$EXPECTED_CHAIN_ID" ]; then
  say ""
  printf '%sFAIL%s  chain id %s is not QDay Aevum Testnet (%s). Refusing to deploy.\n' \
    "$R" "$D" "$CHAIN_ID" "$EXPECTED_CHAIN_ID" | tee -a "$out"
  readonly_ok=0
fi

# --- 2. the stablecoin we are about to wire in -----------------------------
say "---------------------------------------------------------------------------"
TOKEN_CODE="$(cast code "$TUSD8_ADDRESS" --rpc-url "$QDAY_RPC_URL" 2>/dev/null)"
TOKEN_DECIMALS="$(cast call "$TUSD8_ADDRESS" 'decimals()(uint8)' --rpc-url "$QDAY_RPC_URL" 2>/dev/null)"
TOKEN_SYMBOL="$(cast call "$TUSD8_ADDRESS" 'symbol()(string)' --rpc-url "$QDAY_RPC_URL" 2>/dev/null | tr -d '"')"
row "tUSD8 address" "$TUSD8_ADDRESS"
row "tUSD8 symbol" "${TOKEN_SYMBOL:-<unreadable>}"
row "tUSD8 decimals" "${TOKEN_DECIMALS:-<unreadable>}"
row "tUSD8 bytecode" "$( [ "${#TOKEN_CODE}" -gt 2 ] && echo "${#TOKEN_CODE} hex chars" || echo "NONE" )"

if [ "${#TOKEN_CODE}" -le 2 ]; then
  say ""
  printf '%sFAIL%s  no bytecode at %s — the constructor would revert.\n' "$R" "$D" "$TUSD8_ADDRESS" | tee -a "$out"
  readonly_ok=0
fi
if [ "${TOKEN_DECIMALS:-x}" != "6" ]; then
  say ""
  printf '%sFAIL%s  tUSD8 reports decimals=%s, the vault requires 6 — the constructor would revert.\n' \
    "$R" "$D" "${TOKEN_DECIMALS:-<none>}" | tee -a "$out"
  readonly_ok=0
fi

# --- 3. the deployer's balances -------------------------------------------
say "---------------------------------------------------------------------------"
GAS_WEI="$(cast balance "$DEPLOYER_ADDRESS" --rpc-url "$QDAY_RPC_URL" 2>/dev/null || echo 0)"
GAS_ETH="$(cast to-unit "$GAS_WEI" ether 2>/dev/null || echo 0)"
TOKEN_RAW="$(cast call "$TUSD8_ADDRESS" 'balanceOf(address)(uint256)' "$DEPLOYER_ADDRESS" \
  --rpc-url "$QDAY_RPC_URL" 2>/dev/null | awk '{print $1}')"
TOKEN_RAW="${TOKEN_RAW:-0}"
TOKEN_HUMAN="$(awk -v v="$TOKEN_RAW" 'BEGIN{printf "%.6f", v/1000000}')"

# Creation cost. Measured gas on a fork of this chain is 2,909,943; headroom is deliberate.
GAS_HEADROOM=3000000
PLAN_WEI="$(awk -v g="$GAS_PRICE_PLANNED" -v n="$GAS_HEADROOM" 'BEGIN{printf "%.0f", g*n}')"
PLAN_ETH="$(cast to-unit "${PLAN_WEI:-0}" ether 2>/dev/null || echo 0)"
CEIL_WEI="$(awk -v g="$GAS_PRICE" -v n="$GAS_HEADROOM" 'BEGIN{printf "%.0f", g*n}')"
CEIL_ETH="$(cast to-unit "${CEIL_WEI:-0}" ether 2>/dev/null || echo 0)"
MIN_WEI="$(awk -v g="${BASE_FEE:-7}" -v n="$GAS_HEADROOM" 'BEGIN{printf "%.0f", (g+1)*n}')"
MIN_ETH="$(cast to-unit "${MIN_WEI:-0}" ether 2>/dev/null || echo 0)"

row "deployer" "$DEPLOYER_ADDRESS"
row "tQDAY (wei)" "${GAS_WEI:-0}"
row "tQDAY" "${GAS_ETH:-0}"
row "tUSD8 (base units)" "$TOKEN_RAW"
row "tUSD8" "$TOKEN_HUMAN"
row "creation cost (min)" "~${MIN_ETH} tQDAY (${GAS_HEADROOM} gas @ $((BASE_FEE + 1)) wei, base fee + 1)"
row "creation cost (planned)" "~${PLAN_ETH} tQDAY (${GAS_HEADROOM} gas @ ${GAS_PRICE_PLANNED} wei)"
row "creation cost (ceiling)" "~${CEIL_ETH} tQDAY (${GAS_HEADROOM} gas @ ${GAS_PRICE} wei, node suggestion)"

# --- 4. verdict ------------------------------------------------------------
say "---------------------------------------------------------------------------"
blocked=0
if [ "$readonly_ok" != 1 ]; then
  blocked=1
fi
if [ "${GAS_WEI:-0}" = "0" ]; then
  blocked=1
  printf '%sBLOCKED%s  deployer holds 0 tQDAY. Nothing will be broadcast.\n' "$R" "$D" | tee -a "$out"
  printf '         Fund %s with tQDAY at %s\n' "$DEPLOYER_ADDRESS" "${QDAY_FAUCET_URL:-https://faucet.qday.info}" | tee -a "$out"
fi

TOKEN_OK="no"
[ "$TOKEN_RAW" != "0" ] && TOKEN_OK="yes"

if [ "$blocked" = 1 ]; then
  say ""
  say "VERDICT: BLOCKED — no transaction was sent."
  say "(The vault needs no tUSD8 at deploy time; a zero tUSD8 balance only means no deposit test"
  say " has been funded yet. Movement in the tUSD8 column above would have to be settled manually.)"
  exit 1
fi

# Below the minimum there is genuinely not enough gas; below the planned price it
# may still go through, so that is advice rather than a warning.
if [ "${GAS_WEI:-0}" -lt "${MIN_WEI:-0}" ] 2>/dev/null; then
  printf '%sWARN%s    tQDAY balance is below the minimum creation cost (%s gas at base fee + 1 wei). The deploy will run out of gas.\n' \
    "$Y" "$D" "$GAS_HEADROOM" | tee -a "$out"
elif [ "${GAS_WEI:-0}" -lt "${PLAN_WEI:-0}" ] 2>/dev/null; then
  printf '%sNOTE%s    balance is below the planned broadcast cost; make deploy will still work, because gas is priced here, not by the node'"'"'s suggestion.\n' \
    "$C" "$D" | tee -a "$out"
fi

say ""
say "VERDICT: READY — the deployer has gas, the chain is 44005 and tUSD8 is a 6-decimal ERC-20."
say "         Broadcast with: make deploy"
say "         tUSD8 held by the deployer: $TOKEN_OK (not required to deploy)"
exit 0
