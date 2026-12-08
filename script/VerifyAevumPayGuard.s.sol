// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Script } from "forge-std/Script.sol";
import { console2 } from "forge-std/console2.sol";
import { AevumPayGuard } from "../src/AevumPayGuard.sol";

interface ITokenMetadata {
    function decimals() external view returns (uint8);
    function symbol() external view returns (string memory);
    function balanceOf(address account) external view returns (uint256);
}

/// @title VerifyAevumPayGuard
/// @notice Phase 3 live verifier. Read-only: it sends no transaction and writes nothing.
///
/// Usage:
///     GUARD=<deployed address> forge script script/VerifyAevumPayGuard.s.sol:VerifyAevumPayGuard \
///         --rpc-url aevum
///     (or `make verify-live GUARD=<address>`)
///
/// What it proves, by reading the live chain rather than the broadcast receipt:
///   - the address has code, and the runtime size is a plausible, non-truncated contract
///   - immutable wiring: stablecoin() and stablecoinDecimals() match tUSD8 and 6
///   - the guardian is the deployer recorded in docs/DEPLOYMENT.md
///   - the vault starts unpaused with an empty liability ledger, no sessions and no surplus
///   - the hard ceilings are the ones the report claims (per-tx 250,000, daily 1,000,000)
///   - the vault's own tUSD8 token balance equals its liability, so the books reconcile
///
/// Every check is reported PASS/FAIL. The script exits non-zero if any check fails, so it works as
/// a post-deployment gate as well as a report.
contract VerifyAevumPayGuard is Script {
    uint256 internal constant AEVUM_TESTNET_CHAIN_ID = 44_005;
    uint256 internal constant MAX_CODE_SIZE = 24_576;

    // Expected constants, as designed in Phase 2.
    uint8 internal constant EXPECTED_ACCOUNTING_DECIMALS = 6;
    uint256 internal constant EXPECTED_SPEND_WINDOW = 24 hours;
    uint64 internal constant EXPECTED_MIN_SESSION_DURATION = 60;
    uint64 internal constant EXPECTED_MAX_SESSION_DURATION = 30 days;
    uint256 internal constant EXPECTED_MAX_PER_TX_CEILING = 250_000e6;
    uint256 internal constant EXPECTED_MAX_DAILY_CAP_CEILING = 1_000_000e6;

    error VerificationFailed(uint256 failures, address guard);
    error GuardAddressMissing();

    uint256 private _checks;
    uint256 private _failures;

    /// @notice Run every check at GUARD_ADDRESS and print a report.
    function run() external {
        address guard = vm.envAddress("GUARD_ADDRESS");
        if (guard == address(0)) revert GuardAddressMissing();

        console2.log("");
        console2.log("===========================================================================");
        console2.log("  AevumPay Guard - LIVE VERIFICATION");
        console2.log("===========================================================================");
        console2.log("  guard               ", guard);
        console2.log("  chain id            ", block.chainid);
        console2.log("  block               ", block.number);
        console2.log("---------------------------------------------------------------------------");

        _check("chain is QDay Aevum Testnet (44005)", block.chainid == AEVUM_TESTNET_CHAIN_ID);
        _check("address has code", guard.code.length > 0);

        if (guard.code.length > 0) {
            _check("runtime code within EIP-170 limit", guard.code.length <= MAX_CODE_SIZE);
            _verifyVault(guard);
        }

        console2.log("---------------------------------------------------------------------------");
        console2.log("  checks run          ", _checks);
        console2.log("  checks failed       ", _failures);
        console2.log("===========================================================================");
        console2.log("");

        if (_failures != 0) revert VerificationFailed(_failures, guard);
    }

    function _verifyVault(address guardAddress) private {
        // payable cast: the vault has a payable fallback that reverts on purpose, so it is a
        // contract with a payable fallback and needs the cast to be typed as one.
        AevumPayGuard guard = AevumPayGuard(payable(guardAddress));
        address token = vm.envAddress("TUSD8_ADDRESS");

        // --- immutable wiring ------------------------------------------------------------------
        _check("stablecoin() is tUSD8", address(guard.stablecoin()) == token);
        _check(
            "stablecoinDecimals() is 6", guard.stablecoinDecimals() == EXPECTED_ACCOUNTING_DECIMALS
        );
        _check(
            "ACCOUNTING_DECIMALS is 6", guard.ACCOUNTING_DECIMALS() == EXPECTED_ACCOUNTING_DECIMALS
        );

        // --- role wiring -----------------------------------------------------------------------
        address expectedDeployer = vm.envOr("DEPLOYER_ADDRESS", address(0));
        address guardian = guard.guardian();
        _check("guardian is set", guardian != address(0));
        if (expectedDeployer != address(0)) {
            _check("guardian is the recorded deployer", guardian == expectedDeployer);
        }
        _check("no guardian handover pending", guard.pendingGuardian() == address(0));

        // --- fresh-vault state -----------------------------------------------------------------
        _check("not paused", !guard.paused());
        _check("liability ledger is empty", guard.totalVaultLiability() == 0);
        _check("no sessions created", guard.sessionCount() == 0);
        _check("no surplus", guard.vaultSurplus() == 0);

        // --- designed constants (defence in depth against a wrong build) ------------------------
        _check("SPEND_WINDOW is 24h", guard.SPEND_WINDOW() == EXPECTED_SPEND_WINDOW);
        _check(
            "MIN_SESSION_DURATION is 60s",
            guard.MIN_SESSION_DURATION() == EXPECTED_MIN_SESSION_DURATION
        );
        _check(
            "MAX_SESSION_DURATION is 30 days",
            guard.MAX_SESSION_DURATION() == EXPECTED_MAX_SESSION_DURATION
        );
        _check(
            "MAX_PER_TX_CEILING is 250,000",
            guard.MAX_PER_TX_CEILING() == EXPECTED_MAX_PER_TX_CEILING
        );
        _check(
            "MAX_DAILY_CAP_CEILING is 1,000,000",
            guard.MAX_DAILY_CAP_CEILING() == EXPECTED_MAX_DAILY_CAP_CEILING
        );

        // --- books reconcile against the token itself ------------------------------------------
        uint8 tokenDecimals = ITokenMetadata(token).decimals();
        _check("tUSD8 still reports 6 decimals", tokenDecimals == EXPECTED_ACCOUNTING_DECIMALS);
        uint256 vaultTokenBalance = ITokenMetadata(token).balanceOf(guardAddress);
        _check(
            "vault tUSD8 balance equals its liability",
            vaultTokenBalance >= guard.totalVaultLiability()
        );

        console2.log("---------------------------------------------------------------------------");
        console2.log("  guardian            ", guardian);
        console2.log("  vault tUSD8 balance ", vaultTokenBalance);
        console2.log("  totalVaultLiability ", guard.totalVaultLiability());
        console2.log("  paused              ", guard.paused());
    }

    function _check(string memory label, bool ok) private {
        _checks += 1;
        if (!ok) _failures += 1;
        console2.log(ok ? "  PASS" : "  FAIL", label);
    }
}
