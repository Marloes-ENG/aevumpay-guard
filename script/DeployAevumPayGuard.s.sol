// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Script } from "forge-std/Script.sol";
import { console2 } from "forge-std/console2.sol";
import { AevumPayGuard } from "../src/AevumPayGuard.sol";

/// @dev Metadata the vault itself does not expose through its own IERC20 interface (it snapshots
///      decimals with a staticcall). Declared locally so src/ is untouched by deployment tooling.
interface ITokenMetadata {
    function decimals() external view returns (uint8);
    function symbol() external view returns (string memory);
    function balanceOf(address account) external view returns (uint256);
}

/// @title DeployAevumPayGuard
/// @notice Phase 3 deployment script for AevumPayGuard on the QDay Aevum Testnet (chain 44005).
///
/// Usage (live testnet):
///     forge script script/DeployAevumPayGuard.s.sol:DeployAevumPayGuard \
///         --rpc-url aevum --broadcast
///
/// Usage (simulation only, no transaction sent — drop `--broadcast`):
///     forge script script/DeployAevumPayGuard.s.sol:DeployAevumPayGuard --rpc-url aevum
///
/// The deployer key is read from .env inside the script (`vm.envUint`) and handed straight to
/// `vm.startBroadcast(uint256)`. It is therefore never passed on a command line, never appears in
/// `ps`, and is never logged. The private key does not need `--private-key` or `--account`.
///
/// Guards, all of which abort before any transaction is signed:
///   1. Chain must be 44005 (QDay Aevum Testnet), with no override. A rehearsal on a local node
///      reports 44005 too, so it is told apart by its RPC URL (http://127.0.0.1:...) and by its
///      tx hash not resolving on explorer-test.qday.info — never by a flag in this script.
///   2. TUSD8_ADDRESS must be set and must have code.
///   3. The key in .env must match DEPLOYER_ADDRESS when that is set.
///   4. The deployer must hold gas (tQDAY). With tQDAY at zero this script reverts and sends
///      nothing, which is the Phase 3 funding gate.
///   5. The token must report 6 decimals, since the constructor reverts otherwise. Reading it here
///      turns a wasted transaction into a clear pre-broadcast error.
///
/// After deploying, the script reads the new contract back on chain and asserts its wiring. It
/// never trusts the broadcast alone.
///
/// This script writes no records. A live deployment is recorded by hand in docs/DEPLOYMENT.md from
/// the values printed here plus broadcast/DeployAevumPayGuard.s.sol/44005/run-latest.json.
contract DeployAevumPayGuard is Script {
    /// @notice QDay Aevum Testnet. The one chain this deployment is allowed to target.
    uint256 internal constant AEVUM_TESTNET_CHAIN_ID = 44_005;

    /// @notice tUSD8 reports 6 decimals; the vault's constructor rejects anything else.
    uint8 internal constant EXPECTED_TOKEN_DECIMALS = 6;

    /// @notice Rough creation cost used only for the pre-broadcast gas warning, never as a gate.
    uint256 internal constant GAS_HEADROOM_ESTIMATE = 3_000_000;

    error WrongChain(uint256 chainId, uint256 expected);
    error TokenHasNoCode(address token);
    error DeployerKeyMismatch(address addressFromKey, address addressInEnv);
    error DeployerUnfunded(address deployer);
    error UnexpectedTokenDecimals(uint8 found);
    error DeploymentWiringInvalid(string field);

    /// @return guard The deployed AevumPayGuard.
    function run() external returns (AevumPayGuard guard) {
        // ---------------------------------------------------------------------------------------
        // 1. Chain guard. Chain 44005 only: this script cannot deploy anywhere else, and there is
        //    no override, so a rehearsal must run on a node that reports 44005 and is told apart by
        //    its RPC URL rather than by a flag.
        // ---------------------------------------------------------------------------------------
        uint256 chainId = block.chainid;
        if (chainId != AEVUM_TESTNET_CHAIN_ID) revert WrongChain(chainId, AEVUM_TESTNET_CHAIN_ID);

        // ---------------------------------------------------------------------------------------
        // 2. Stablecoin (constructor argument).
        // ---------------------------------------------------------------------------------------
        address token = vm.envAddress("TUSD8_ADDRESS");
        if (token.code.length == 0) revert TokenHasNoCode(token);

        uint8 tokenDecimals = ITokenMetadata(token).decimals();
        if (tokenDecimals != EXPECTED_TOKEN_DECIMALS) {
            revert UnexpectedTokenDecimals(tokenDecimals);
        }
        string memory tokenSymbol = ITokenMetadata(token).symbol();

        // ---------------------------------------------------------------------------------------
        // 3. Deployer: derive the address from the key and cross-check .env.
        // ---------------------------------------------------------------------------------------
        uint256 deployerKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);

        address deployerInEnv = vm.envOr("DEPLOYER_ADDRESS", address(0));
        if (deployerInEnv != address(0) && deployerInEnv != deployer) {
            revert DeployerKeyMismatch(deployer, deployerInEnv);
        }

        // ---------------------------------------------------------------------------------------
        // 4. Funding gate. No gas means no transaction, and this is where Phase 3 stops.
        // ---------------------------------------------------------------------------------------
        uint256 gasBalance = deployer.balance;
        if (gasBalance == 0) revert DeployerUnfunded(deployer);

        // ---------------------------------------------------------------------------------------
        // Banner. Printed before the broadcast so a dry run is still fully attributable.
        // ---------------------------------------------------------------------------------------
        console2.log("");
        console2.log("===========================================================================");
        console2.log("  AevumPay Guard - deployment on QDay Aevum Testnet (chain 44005)");
        console2.log("===========================================================================");
        console2.log("  chain id            ", chainId);
        console2.log("  block at start      ", block.number);
        console2.log("  NOTE: chain 44005 is also what a local rehearsal node reports.");
        console2.log("  Confirm the RPC in the command is the public testnet, and that the tx");
        console2.log("  hash later resolves on explorer-test.qday.info, before recording it.");
        console2.log("  deployer            ", deployer);
        console2.log("  deployer tQDAY (wei)", gasBalance);
        console2.log("  tUSD8 (constructor) ", token);
        console2.log("  tUSD8 symbol        ", tokenSymbol);
        console2.log("  tUSD8 decimals      ", tokenDecimals);
        console2.log("---------------------------------------------------------------------------");

        // The balance must cover the whole creation estimate at the price this run is pinned to.
        // Cheap to check, prevents a mid-deploy out-of-gas revert that would burn gas and leave no
        // vault. If the balance is short, either lower the gas price or wait for the faucet.
        if (tx.gasprice > 0 && gasBalance < GAS_HEADROOM_ESTIMATE * tx.gasprice) {
            revert DeployerUnfunded(deployer);
        }

        // ---------------------------------------------------------------------------------------
        // 5. Deploy. Key goes straight from .env to startBroadcast, never via argv.
        // ---------------------------------------------------------------------------------------
        vm.startBroadcast(deployerKey);
        guard = new AevumPayGuard(token);
        vm.stopBroadcast();

        address guardAddress = address(guard);

        // ---------------------------------------------------------------------------------------
        // 6. Read the new contract back on chain. The broadcast is not evidence; this is.
        // ---------------------------------------------------------------------------------------
        if (guardAddress.code.length == 0) {
            revert DeploymentWiringInvalid("no code at predicted address");
        }
        if (address(guard.stablecoin()) != token) revert DeploymentWiringInvalid("stablecoin");
        if (guard.stablecoinDecimals() != tokenDecimals) {
            revert DeploymentWiringInvalid("stablecoinDecimals");
        }
        if (guard.guardian() != deployer) revert DeploymentWiringInvalid("guardian");
        if (guard.paused()) revert DeploymentWiringInvalid("paused");
        if (guard.totalVaultLiability() != 0) {
            revert DeploymentWiringInvalid("totalVaultLiability");
        }
        if (guard.sessionCount() != 0) revert DeploymentWiringInvalid("sessionCount");

        console2.log("  guard address       ", guardAddress);
        console2.log("  runtime code size   ", guardAddress.code.length);
        console2.log("  owner / guardian    ", guard.guardian());
        console2.log("  stablecoin()        ", address(guard.stablecoin()));
        console2.log("  paused()            ", guard.paused());
        console2.log("  totalVaultLiability ", guard.totalVaultLiability());
        console2.log("---------------------------------------------------------------------------");
        console2.log("  Readback checks passed: wiring, pause state and empty ledger all match.");
        console2.log("");
        console2.log("  Next steps for a LIVE run:");
        console2.log(
            "    1. tx hash + block: broadcast/DeployAevumPayGuard.s.sol/44005/run-latest.json"
        );
        console2.log("    2. verify on chain:  make verify-live GUARD=<address>");
        console2.log("    3. publish source:   make verify-source GUARD=<address>");
        console2.log("    4. record it:        docs/DEPLOYMENT.md section 1");
        console2.log("===========================================================================");
        console2.log("");
    }
}
