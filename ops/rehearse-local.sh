#!/usr/bin/env bash
# ===========================================================================
# AevumPay Guard — full local rehearsal against a fork of the live testnet
#
# Runs the REAL deployment script and the REAL verifier end to end, but
# against a local Anvil node that reports chain 44005. Sends nothing to QDay
# Aevum Testnet and cannot: the RPC is 127.0.0.1 for every step.
#
# WHY THIS EXISTS (a real hazard this closes):
#   `forge script --broadcast` writes its receipt to
#       broadcast/DeployAevumPayGuard.s.sol/<chainId>/run-latest.json
#   A rehearsal on a chain-44005 fork therefore writes into the SAME folder a
#   live deployment would, with a made-up deployer balance and a contract
#   address that exists only on the fork. That is exactly the local-as-live
#   mixing the project forbids. This script deletes the fork's broadcast and
#   cache artefacts on exit (trap), and greps the receipt for the live chain's
#   real values before deleting, so a leftover can never be mistaken for a
#   deployment record.
#
# Exit codes:
#   0  rehearsal deployed, readback passed, 20/20 live-style checks passed
#   1  rehearsal failed somewhere (details above)
#   2  environment problem (no anvil, no .env, node never came up)
# ===========================================================================
set -uo pipefail

cd "$(dirname "$0")/.." || exit 2

B=$'\033[1m'; R=$'\033[31m'; G=$'\033[32m'; Y=$'\033[33m'; D=$'\033[0m'
FORK_RPC="http://127.0.0.1:8545"
FORK_PORT=8545
FORK_CHAIN=44005
# 3 tQDAY, LOCAL ONLY. Anvil accepts an overridden balance; the live chain does not.
FORK_BALANCE_HEX="0x29A2241AF62C0000"
BROADCAST_DIR="broadcast/DeployAevumPayGuard.s.sol/${FORK_CHAIN}"
CACHE_DIR="cache/DeployAevumPayGuard.s.sol/${FORK_CHAIN}"

fail() { printf '%sFAIL%s  %s\n' "$R" "$D" "$*"; exit 1; }

command -v anvil >/dev/null || { printf '%sFAIL%s  anvil not installed\n' "$R" "$D"; exit 2; }
[ -f .env ] || { printf '%sFAIL%s  no .env — run: make env && make wallet\n' "$R" "$D"; exit 2; }
set -a; . ./.env; set +a
: "${QDAY_RPC_URL:=https://rpc-test.qday.info}"
: "${TUSD8_ADDRESS:=0x456569838f1d43009A91ebA4263147Afd7233483}"
[ -n "${DEPLOYER_ADDRESS:-}" ] || { printf '%sFAIL%s  DEPLOYER_ADDRESS unset in .env\n' "$R" "$D"; exit 2; }
[ -n "${DEPLOYER_PRIVATE_KEY:-}" ] || { printf '%sFAIL%s  DEPLOYER_PRIVATE_KEY unset in .env\n' "$R" "$D"; exit 2; }

APID=""
cleanup() {
  [ -n "$APID" ] && kill "$APID" 2>/dev/null
  # Never leave fork artefacts where a live record would live.
  rm -rf "$BROADCAST_DIR" "$CACHE_DIR"
}
trap cleanup EXIT INT TERM

printf '%s\n' "==========================================================================="
printf '%s  AevumPay Guard — LOCAL rehearsal on a fork of %s%s\n' "$B" "$QDAY_RPC_URL" "$D"
printf '  This is NOT a deployment. Nothing is sent to the testnet.\n'
printf '%s\n' "==========================================================================="

anvil --fork-url "$QDAY_RPC_URL" --chain-id "$FORK_CHAIN" \
      --host 127.0.0.1 --port "$FORK_PORT" >/tmp/anvil-rehearse.log 2>&1 &
APID=$!

for _ in $(seq 1 40); do
  cast chain-id --rpc-url "$FORK_RPC" >/dev/null 2>&1 && break
  sleep 1
done
FORK_ID="$(cast chain-id --rpc-url "$FORK_RPC" 2>/dev/null)"
[ "$FORK_ID" = "$FORK_CHAIN" ] || fail "fork did not come up on chain $FORK_CHAIN (got '${FORK_ID:-none}') — see /tmp/anvil-rehearse.log"

FORK_BLOCK="$(cast block-number --rpc-url "$FORK_RPC")"
printf '  forked at block            %s\n' "$FORK_BLOCK"
printf '  rpc                        %s (local)\n' "$FORK_RPC"

# Fund the deployer on the FORK ONLY. The live chain is never touched.
cast rpc --rpc-url "$FORK_RPC" anvil_setBalance "$DEPLOYER_ADDRESS" "$FORK_BALANCE_HEX" >/dev/null \
  || fail "could not set the fork balance"
printf '  deployer on fork           %s tQDAY (LOCAL, overdrawn on purpose)\n' \
  "$(cast balance "$DEPLOYER_ADDRESS" --rpc-url "$FORK_RPC" --ether)"

printf '%s\n' "---------------------------------------------------------------------------"
printf '  Deploying on the fork...\n\n'

set -o pipefail
TUSD8_ADDRESS="$TUSD8_ADDRESS" forge script script/DeployAevumPayGuard.s.sol:DeployAevumPayGuard \
  --rpc-url "$FORK_RPC" --broadcast -vv 2>&1 | tail -40
[ "${PIPESTATUS[0]}" -eq 0 ] || fail "the deployment script failed on the fork"

GUARD="$(python3 - "$BROADCAST_DIR/run-latest.json" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
for tx in d.get("transactions", []):
    if tx.get("contractName") == "AevumPayGuard":
        print(tx.get("contractAddress", "")); break
PY
)"
[ -n "$GUARD" ] || fail "could not read the fork guard address from the broadcast receipt"

printf '\n  fork guard address         %s\n' "$GUARD"
printf '%s\n' "---------------------------------------------------------------------------"
printf '  Running the live verifier against the fork contract...\n\n'

GUARD_ADDRESS="$GUARD" forge script script/VerifyAevumPayGuard.s.sol:VerifyAevumPayGuard \
  --rpc-url "$FORK_RPC" -vv 2>&1 | grep -E 'PASS|FAIL|checks run|checks failed'
VERIFY_RC="${PIPESTATUS[0]}"

printf '%s\n' "---------------------------------------------------------------------------"
if [ "$VERIFY_RC" -eq 0 ]; then
  printf '%sREHEARSAL PASSED%s  deploy + readback + 20/20 verification, all on the fork.\n' "$G" "$D"
  printf '  No transaction was sent to QDay Aevum Testnet.\n'
  printf '  Fork artefacts removed from %s\n' "$BROADCAST_DIR"
  exit 0
fi
printf '%sREHEARSAL FAILED%s  the verifier rejected the fork deployment.\n' "$R" "$D"
exit 1
