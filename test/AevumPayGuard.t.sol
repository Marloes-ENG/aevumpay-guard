// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import { Test } from "forge-std/Test.sol";
import { AevumPayGuard } from "../src/AevumPayGuard.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";

/// @notice Local-only test suite for AevumPayGuard. Nothing here touches the Aevum Testnet:
///         every test runs against an in-memory mock tUSD8 in the Foundry EVM.
contract AevumPayGuardTest is Test {
    MockERC20 internal token;
    AevumPayGuard internal guard;

    address internal owner;
    address internal agent;
    address internal recipient;
    address internal recipient2;
    address internal stranger;
    address internal guardian;

    uint256 internal constant T0 = 1_700_000_000; // fixed clock, so windows are deterministic
    uint256 internal constant UNIT = 1e6; // 1.0 tUSD8 in base units (6 decimals)
    uint256 internal constant FUNDING = 1_000_000 * UNIT;

    uint256 internal constant DAY = 24 hours;

    function setUp() public {
        vm.warp(T0);

        token = new MockERC20("Mock tUSD8", "tUSD8", 6);
        guard = new AevumPayGuard(address(token));

        owner = makeAddr("owner");
        agent = makeAddr("agent");
        recipient = makeAddr("recipient");
        recipient2 = makeAddr("recipient2");
        stranger = makeAddr("stranger");
        guardian = address(this); // the test contract deployed the guard, so it is the guardian

        token.mint(owner, FUNDING);
        vm.prank(owner);
        token.approve(address(guard), type(uint256).max);
    }

    // ------------------------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------------------------

    function _deposit(uint256 amount) internal {
        vm.prank(owner);
        guard.deposit(amount);
    }

    function _openSession(uint256 maxPerTx, uint256 dailyCap, uint64 duration)
        internal
        returns (uint256 sessionId)
    {
        vm.prank(owner);
        sessionId = guard.createSession(agent, maxPerTx, dailyCap, duration);
    }

    function _allow(address who, bool allowed) internal {
        vm.prank(owner);
        guard.setRecipientAllowed(who, allowed);
    }

    function _pay(uint256 amount, string memory ref_) internal {
        vm.prank(agent);
        guard.executeAgentPayment(owner, recipient, amount, ref_);
    }

    /// @dev Deposit 1,000 tUSD8, open a 100/200 per-tx/daily session for one day, allow 2 payees.
    function _readyVault() internal {
        _deposit(1000 * UNIT);
        _openSession(100 * UNIT, 200 * UNIT, 1 days);
        _allow(recipient, true);
        _allow(recipient2, true);
    }

    /// @dev Same as _readyVault, but with a session long enough to slide the 24h window across.
    function _readyVaultLong() internal {
        _deposit(1000 * UNIT);
        _openSession(100 * UNIT, 200 * UNIT, 7 days);
        _allow(recipient, true);
        _allow(recipient2, true);
    }

    function _session()
        internal
        view
        returns (
            uint256 maxPerTx,
            uint256 dailyCap,
            uint256 totalSpent,
            uint256 spentInWindow,
            uint64 createdAt,
            uint64 expiresAt,
            uint64 revokedAt,
            uint256 sessionId,
            bool active
        )
    {
        return guard.sessions(owner, agent);
    }

    function _assertBooksBalance() internal view {
        assertEq(guard.vaultSurplus(), int256(0), "vault surplus must be exactly zero");
        assertEq(
            token.balanceOf(address(guard)),
            guard.totalVaultLiability(),
            "held token must equal total liability"
        );
    }

    // ====================================================================================
    // 1. Construction & asset separation
    // ====================================================================================

    function test_Constructor_RecordsStablecoinAndDecimals() public view {
        assertEq(address(guard.stablecoin()), address(token));
        assertEq(guard.stablecoinDecimals(), 6);
        assertEq(guard.ACCOUNTING_DECIMALS(), 6);
        assertEq(guard.guardian(), guardian);
        assertEq(guard.sessionCount(), 0);
        assertEq(guard.totalVaultLiability(), 0);
        assertFalse(guard.paused());
    }

    function test_Constructor_RevertsOnZeroAddress() public {
        vm.expectRevert(AevumPayGuard.ZeroAddress.selector);
        new AevumPayGuard(address(0));
    }

    function test_Constructor_RevertsOnNonSixDecimalToken() public {
        MockERC20 eighteen = new MockERC20("Wrapped QDAY", "wQDAY", 18);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.InvalidStablecoinDecimals.selector, 18)
        );
        new AevumPayGuard(address(eighteen));
    }

    function test_Constructor_RevertsWhenTokenHasNoDecimals() public {
        // A contract with no decimals() at all must not be accepted as the accounting token.
        vm.expectRevert(AevumPayGuard.TokenCallFailed.selector);
        new AevumPayGuard(address(0xdEaD));
    }

    function test_RejectsNativeTQday() public {
        vm.deal(stranger, 1 ether);
        vm.prank(stranger);
        (bool ok, bytes memory ret) = address(guard).call{ value: 1 ether }("");
        assertFalse(ok, "native tQDAY must be rejected");
        assertEq(
            bytes32(ret),
            bytes32(AevumPayGuard.NativeTokenNotAccepted.selector),
            "revert reason mismatch"
        );
        assertEq(address(guard).balance, 0);
    }

    // ====================================================================================
    // 2. Deposits
    // ====================================================================================

    function test_Deposit_CreditsInternalLedger() public {
        uint256 amount = 250 * UNIT;

        vm.expectEmit(true, true, true, true, address(guard));
        emit AevumPayGuard.Deposited(owner, amount, amount, amount);

        _deposit(amount);

        assertEq(guard.vaultBalance(owner), amount);
        assertEq(guard.totalVaultLiability(), amount);
        assertEq(token.balanceOf(address(guard)), amount);
        assertEq(token.balanceOf(owner), FUNDING - amount);
        _assertBooksBalance();
    }

    function test_Deposit_RevertsOnZeroAmount() public {
        vm.prank(owner);
        vm.expectRevert(AevumPayGuard.ZeroAmount.selector);
        guard.deposit(0);
    }

    function test_Deposit_RevertsWithoutAllowance() public {
        vm.prank(stranger);
        vm.expectRevert(AevumPayGuard.TokenCallFailed.selector);
        guard.deposit(1 * UNIT);
    }

    function test_Deposit_RevertsOnFeeOnTransferToken() public {
        token.setFeeBips(100); // 1% taken in flight: vault would receive less than it owes
        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(
                AevumPayGuard.UnexpectedTokenDelta.selector, 100 * UNIT, 99 * UNIT
            )
        );
        guard.deposit(100 * UNIT);
        assertEq(guard.vaultBalance(owner), 0);
    }

    function test_Deposit_BlockedWhilePaused() public {
        guard.setPaused(true);
        vm.prank(owner);
        vm.expectRevert(AevumPayGuard.ContractPaused.selector);
        guard.deposit(10 * UNIT);
    }

    // ====================================================================================
    // 3. Withdrawals
    // ====================================================================================

    function test_Withdraw_ReturnsFundsAndClearsLedger() public {
        _deposit(300 * UNIT);

        vm.expectEmit(true, true, true, true, address(guard));
        emit AevumPayGuard.Withdrawn(owner, 120 * UNIT, 180 * UNIT, 180 * UNIT);

        vm.prank(owner);
        guard.withdraw(120 * UNIT);

        assertEq(guard.vaultBalance(owner), 180 * UNIT);
        assertEq(guard.totalVaultLiability(), 180 * UNIT);
        assertEq(token.balanceOf(owner), FUNDING - 180 * UNIT);
        _assertBooksBalance();
    }

    function test_Withdraw_RevertsAboveOwnBalance() public {
        _deposit(10 * UNIT);
        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(
                AevumPayGuard.InsufficientVaultBalance.selector, owner, 11 * UNIT, 10 * UNIT
            )
        );
        guard.withdraw(11 * UNIT);
    }

    function test_Withdraw_OnlyTouchesCallersOwnBalance() public {
        _deposit(50 * UNIT);
        token.mint(stranger, 10 * UNIT);
        vm.startPrank(stranger);
        token.approve(address(guard), type(uint256).max);
        guard.deposit(10 * UNIT);
        vm.expectRevert(
            abi.encodeWithSelector(
                AevumPayGuard.InsufficientVaultBalance.selector, stranger, 11 * UNIT, 10 * UNIT
            )
        );
        guard.withdraw(11 * UNIT);
        vm.stopPrank();
        assertEq(guard.vaultBalance(owner), 50 * UNIT);
    }

    function test_Withdraw_StillWorksWhilePaused() public {
        _deposit(40 * UNIT);
        guard.setPaused(true);

        vm.prank(owner);
        guard.withdraw(40 * UNIT);

        assertEq(guard.vaultBalance(owner), 0);
        assertEq(token.balanceOf(owner), FUNDING);
        _assertBooksBalance();
    }

    function test_Withdraw_RevertsOnZeroAmount() public {
        _deposit(1 * UNIT);
        vm.prank(owner);
        vm.expectRevert(AevumPayGuard.ZeroAmount.selector);
        guard.withdraw(0);
    }

    // ====================================================================================
    // 4. Session creation — parameters, ceilings, lifetimes
    // ====================================================================================

    function test_CreateSession_StoresScopedTerms() public {
        uint256 maxPerTx = 25 * UNIT;
        uint256 dailyCap = 90 * UNIT;

        vm.expectEmit(true, true, true, true, address(guard));
        emit AevumPayGuard.SessionCreated(
            owner, agent, 1, maxPerTx, dailyCap, uint64(T0), uint64(T0 + 1 hours)
        );

        uint256 id = _openSession(maxPerTx, dailyCap, 1 hours);

        (
            uint256 sMaxPerTx,
            uint256 sDailyCap,
            uint256 totalSpent,
            uint256 spentInWindow,
            uint64 createdAt,
            uint64 expiresAt,
            uint64 revokedAt,
            uint256 sessionId,
            bool active
        ) = _session();

        assertEq(id, 1);
        assertEq(sessionId, 1);
        assertEq(sMaxPerTx, maxPerTx);
        assertEq(sDailyCap, dailyCap);
        assertEq(totalSpent, 0);
        assertEq(spentInWindow, 0);
        assertEq(createdAt, T0);
        assertEq(expiresAt, T0 + 1 hours);
        assertEq(revokedAt, 0);
        assertTrue(active);
        assertEq(guard.sessionCount(), 1);
        assertTrue(guard.isSessionUsable(owner, agent));
    }

    function test_CreateSession_RevertsOnZeroAgent() public {
        vm.prank(owner);
        vm.expectRevert(AevumPayGuard.ZeroAddress.selector);
        guard.createSession(address(0), 1 * UNIT, 1 * UNIT, 1 days);
    }

    function test_CreateSession_RevertsWhenAgentIsOwner() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(AevumPayGuard.InvalidAgent.selector, owner, owner));
        guard.createSession(owner, 1 * UNIT, 1 * UNIT, 1 days);
    }

    function test_CreateSession_RevertsOnZeroMaxPerTx() public {
        vm.prank(owner);
        vm.expectRevert(AevumPayGuard.InvalidSessionParams.selector);
        guard.createSession(agent, 0, 10 * UNIT, 1 days);
    }

    function test_CreateSession_RevertsWhenDailyCapBelowPerTx() public {
        vm.prank(owner);
        vm.expectRevert(AevumPayGuard.InvalidSessionParams.selector);
        guard.createSession(agent, 10 * UNIT, 9 * UNIT, 1 days);
    }

    function test_CreateSession_RevertsAbovePerTxCeiling() public {
        uint256 ceiling = guard.MAX_PER_TX_CEILING();
        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(
                AevumPayGuard.SessionCapAboveCeiling.selector, ceiling + 1, ceiling
            )
        );
        guard.createSession(agent, ceiling + 1, ceiling + 1, 1 days);
    }

    function test_CreateSession_RevertsAboveDailyCeiling() public {
        uint256 ceiling = guard.MAX_DAILY_CAP_CEILING();
        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(
                AevumPayGuard.SessionCapAboveCeiling.selector, ceiling + 1, ceiling
            )
        );
        guard.createSession(agent, 1 * UNIT, ceiling + 1, 1 days);
    }

    function test_CreateSession_RevertsOnTooShortDuration() public {
        uint64 bad = 59;
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(AevumPayGuard.InvalidSessionDuration.selector, bad));
        guard.createSession(agent, 1 * UNIT, 1 * UNIT, bad);
    }

    function test_CreateSession_RevertsOnTooLongDuration() public {
        uint64 bad = 30 days + 1;
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(AevumPayGuard.InvalidSessionDuration.selector, bad));
        guard.createSession(agent, 1 * UNIT, 1 * UNIT, bad);
    }

    function test_CreateSession_RevertsWhenActiveSessionExists() public {
        _openSession(10 * UNIT, 10 * UNIT, 1 days);
        uint64 expiresAt = uint64(T0 + 1 days);

        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.SessionAlreadyActive.selector, agent, expiresAt)
        );
        guard.createSession(agent, 5 * UNIT, 5 * UNIT, 1 hours);
    }

    function test_CreateSession_AllowedAgainAfterRevoke() public {
        _openSession(10 * UNIT, 10 * UNIT, 1 days);
        vm.prank(owner);
        guard.revokeSession(agent);

        uint256 id = _openSession(5 * UNIT, 5 * UNIT, 1 hours);
        assertEq(id, 2);

        (uint256 maxPerTx,,,,,, uint64 revokedAt, uint256 sessionId, bool active) = _session();
        assertEq(maxPerTx, 5 * UNIT);
        assertEq(sessionId, 2);
        assertEq(revokedAt, 0);
        assertTrue(active);
    }

    function test_CreateSession_AllowedAgainAfterExpiry() public {
        _openSession(10 * UNIT, 10 * UNIT, 1 hours);
        vm.warp(T0 + 1 hours); // expiry is inclusive: at expiresAt the session is already dead
        assertFalse(guard.isSessionUsable(owner, agent));

        uint256 id = _openSession(7 * UNIT, 7 * UNIT, 1 hours);
        assertEq(id, 2);
    }

    function test_CreateSession_FreshWindowAfterRecreate() public {
        // Re-issuing a session is an owner decision and starts a clean rolling window. This is
        // deliberate: the principal, not the agent, chooses to re-grant spending power.
        _readyVault();
        _pay(80 * UNIT, "invoice-1");
        assertEq(guard.spendInRollingWindow(owner, agent), 80 * UNIT);

        vm.prank(owner);
        guard.revokeSession(agent);
        _openSession(100 * UNIT, 200 * UNIT, 1 days);

        assertEq(guard.spendInRollingWindow(owner, agent), 0);
        assertEq(guard.remainingDailyAllowance(owner, agent), 200 * UNIT);
        _pay(100 * UNIT, "invoice-2");
    }

    // ====================================================================================
    // 5. Recipient allowlist
    // ====================================================================================

    function test_Allowlist_BlocksUnknownRecipientByDefault() public {
        _deposit(100 * UNIT);
        _openSession(50 * UNIT, 50 * UNIT, 1 days);

        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.RecipientNotAllowed.selector, recipient)
        );
        guard.executeAgentPayment(owner, recipient, 1 * UNIT, "invoice");
    }

    function test_Allowlist_TogglesAndEmits() public {
        _deposit(100 * UNIT);
        _openSession(50 * UNIT, 100 * UNIT, 1 days);

        vm.expectEmit(true, true, true, true, address(guard));
        emit AevumPayGuard.RecipientAllowedSet(owner, recipient, true, T0);
        _allow(recipient, true);

        assertTrue(guard.recipientAllowed(owner, recipient));
        _pay(10 * UNIT, "invoice");

        vm.expectEmit(true, true, true, true, address(guard));
        emit AevumPayGuard.RecipientAllowedSet(owner, recipient, false, T0);
        _allow(recipient, false);
        assertFalse(guard.recipientAllowed(owner, recipient));

        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.RecipientNotAllowed.selector, recipient)
        );
        guard.executeAgentPayment(owner, recipient, 1 * UNIT, "invoice-2");
    }

    function test_Allowlist_IsPerOwner() public {
        _readyVault();
        // A different depositor allowing the same payee must not affect this owner's list.
        assertTrue(guard.recipientAllowed(owner, recipient));
        assertFalse(guard.recipientAllowed(stranger, recipient));
    }

    function test_Allowlist_RevertsOnZeroAddress() public {
        vm.prank(owner);
        vm.expectRevert(AevumPayGuard.ZeroAddress.selector);
        guard.setRecipientAllowed(address(0), true);
    }

    function test_Allowlist_RevertsOnVaultItself() public {
        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.InvalidRecipient.selector, address(guard))
        );
        guard.setRecipientAllowed(address(guard), true);
    }

    // ====================================================================================
    // 6. Agent payments — the happy path and every cap
    // ====================================================================================

    function test_ExecuteAgentPayment_MovesFundsWithinCaps() public {
        _readyVault();
        uint256 amount = 60 * UNIT;

        bytes32 refHash = keccak256(bytes("INV-2026-001"));

        vm.expectEmit(true, true, true, true, address(guard));
        emit AevumPayGuard.AgentPaymentExecuted(
            owner, agent, recipient, amount, amount, 1, refHash, "INV-2026-001"
        );

        vm.prank(agent);
        (uint256 spentInWindow, uint256 remainingDaily) =
            guard.executeAgentPayment(owner, recipient, amount, "INV-2026-001");

        assertEq(spentInWindow, amount);
        assertEq(remainingDaily, 140 * UNIT);
        assertEq(token.balanceOf(recipient), amount);
        assertEq(guard.vaultBalance(owner), 940 * UNIT);
        assertEq(guard.totalVaultLiability(), 940 * UNIT);

        (,, uint256 totalSpent, uint256 sSpent,,,,,) = _session();
        assertEq(totalSpent, amount);
        assertEq(sSpent, amount);
        _assertBooksBalance();
    }

    function test_ExecuteAgentPayment_RevertsOnZeroAmount() public {
        _readyVault();
        vm.prank(agent);
        vm.expectRevert(AevumPayGuard.ZeroAmount.selector);
        guard.executeAgentPayment(owner, recipient, 0, "invoice");
    }

    function test_ExecuteAgentPayment_RevertsOnZeroOwner() public {
        _readyVault();
        vm.prank(agent);
        vm.expectRevert(AevumPayGuard.ZeroAddress.selector);
        guard.executeAgentPayment(address(0), recipient, 1 * UNIT, "invoice");
    }

    function test_ExecuteAgentPayment_RevertsOnZeroRecipient() public {
        _readyVault();
        vm.prank(agent);
        vm.expectRevert(AevumPayGuard.ZeroAddress.selector);
        guard.executeAgentPayment(owner, address(0), 1 * UNIT, "invoice");
    }

    function test_ExecuteAgentPayment_RevertsPayingTheVault() public {
        _readyVault();
        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.InvalidRecipient.selector, address(guard))
        );
        guard.executeAgentPayment(owner, address(guard), 1 * UNIT, "invoice");
    }

    function test_ExecuteAgentPayment_RevertsWithoutSession() public {
        _deposit(100 * UNIT);
        _allow(recipient, true);

        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.NoActiveSession.selector, owner, stranger)
        );
        guard.executeAgentPayment(owner, recipient, 1 * UNIT, "invoice");
    }

    function test_ExecuteAgentPayment_RevertsAboveMaxPerTx() public {
        _readyVault();
        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.ExceedsMaxPerTx.selector, 101 * UNIT, 100 * UNIT)
        );
        guard.executeAgentPayment(owner, recipient, 101 * UNIT, "invoice");
    }

    function test_ExecuteAgentPayment_ExactMaxPerTxIsAllowed() public {
        _readyVault();
        _pay(100 * UNIT, "invoice");
        assertEq(guard.spendInRollingWindow(owner, agent), 100 * UNIT);
    }

    function test_ExecuteAgentPayment_RevertsAboveVaultBalance() public {
        _deposit(30 * UNIT);
        _openSession(100 * UNIT, 200 * UNIT, 1 days);
        _allow(recipient, true);

        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(
                AevumPayGuard.InsufficientVaultBalance.selector, owner, 40 * UNIT, 30 * UNIT
            )
        );
        guard.executeAgentPayment(owner, recipient, 40 * UNIT, "invoice");
    }

    function test_ExecuteAgentPayment_EnforcesDailyCap() public {
        _readyVault(); // cap 200, per-tx 100

        _pay(100 * UNIT, "a");
        _pay(100 * UNIT, "b"); // exactly at the cap
        assertEq(guard.remainingDailyAllowance(owner, agent), 0);

        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(
                AevumPayGuard.ExceedsDailyCap.selector, 200 * UNIT, 1 * UNIT, 200 * UNIT
            )
        );
        guard.executeAgentPayment(owner, recipient, 1 * UNIT, "c");
    }

    function test_ExecuteAgentPayment_DailyCapSpansRecipients() public {
        _deposit(1000 * UNIT);
        _openSession(100 * UNIT, 150 * UNIT, 1 days); // 100 per tx, 150 per rolling day
        _allow(recipient, true);
        _allow(recipient2, true);

        _pay(100 * UNIT, "a"); // 100 of 150 used

        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(
                AevumPayGuard.ExceedsDailyCap.selector, 100 * UNIT, 51 * UNIT, 150 * UNIT
            )
        );
        guard.executeAgentPayment(owner, recipient2, 51 * UNIT, "b");
    }

    function test_ExecuteAgentPayment_CapsArePerSessionPerOwner() public {
        _readyVault(); // agent -> owner: 100/200
        _pay(100 * UNIT, "a");

        // A second agent for the same owner has its own, untouched allowance.
        address agent2 = makeAddr("agent2");
        vm.prank(owner);
        guard.createSession(agent2, 100 * UNIT, 200 * UNIT, 1 days);

        vm.prank(agent2);
        guard.executeAgentPayment(owner, recipient, 100 * UNIT, "b");

        assertEq(guard.vaultBalance(owner), 800 * UNIT); // 1000 - 100 - 100
        _assertBooksBalance();
    }

    function test_ExecuteAgentPayment_CannotReachAnotherOwnersVault() public {
        _readyVault();

        address owner2 = makeAddr("owner2");
        token.mint(owner2, 500 * UNIT);
        vm.startPrank(owner2);
        token.approve(address(guard), type(uint256).max);
        guard.deposit(500 * UNIT);
        guard.setRecipientAllowed(recipient, true);
        vm.stopPrank();

        // The agent holds a session with `owner` only; naming owner2 must not work.
        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.NoActiveSession.selector, owner2, agent)
        );
        guard.executeAgentPayment(owner2, recipient, 1 * UNIT, "invoice");

        assertEq(guard.vaultBalance(owner2), 500 * UNIT);
    }

    // ====================================================================================
    // 7. Session expiry
    // ====================================================================================

    function test_ExecuteAgentPayment_RevertsAfterExpiry() public {
        _readyVault(); // 1 day session
        vm.warp(T0 + 1 days + 1);

        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(
                AevumPayGuard.SessionExpired.selector, owner, agent, uint64(T0 + 1 days)
            )
        );
        guard.executeAgentPayment(owner, recipient, 1 * UNIT, "late invoice");
    }

    function test_ExecuteAgentPayment_RevertsExactlyAtExpiry() public {
        _readyVault();
        vm.warp(T0 + 1 days); // block.timestamp == expiresAt counts as expired

        assertFalse(guard.isSessionUsable(owner, agent));
        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(
                AevumPayGuard.SessionExpired.selector, owner, agent, uint64(T0 + 1 days)
            )
        );
        guard.executeAgentPayment(owner, recipient, 1 * UNIT, "boundary");
    }

    function test_ExecuteAgentPayment_WorksOneSecondBeforeExpiry() public {
        _readyVault();
        vm.warp(T0 + 1 days - 1);
        _pay(10 * UNIT, "last call");
        assertEq(token.balanceOf(recipient), 10 * UNIT);
    }

    // ====================================================================================
    // 8. Revocation
    // ====================================================================================

    function test_RevokeSession_StopsSpendingImmediately() public {
        _readyVault();
        _pay(10 * UNIT, "a");

        vm.expectEmit(true, true, true, true, address(guard));
        emit AevumPayGuard.SessionRevoked(owner, agent, 1, owner, uint64(T0), 10 * UNIT);

        vm.prank(owner);
        guard.revokeSession(agent);

        (,,,,,, uint64 revokedAt,, bool active) = _session();
        assertEq(revokedAt, T0);
        assertFalse(active);
        assertFalse(guard.isSessionUsable(owner, agent));

        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.SessionWasRevoked.selector, owner, agent, T0)
        );
        guard.executeAgentPayment(owner, recipient, 1 * UNIT, "b");
    }

    function test_RevokeSession_OnlySessionOwnerCanRevoke() public {
        _readyVault();
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.NoActiveSession.selector, stranger, agent)
        );
        guard.revokeSession(agent);
        // the real session is untouched
        assertTrue(guard.isSessionUsable(owner, agent));
    }

    function test_RevokeSession_RevertsWhenNothingActive() public {
        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.NoActiveSession.selector, owner, agent)
        );
        guard.revokeSession(agent);
    }

    function test_RevokeSession_RevokingTwiceReverts() public {
        _readyVault();
        vm.startPrank(owner);
        guard.revokeSession(agent);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.NoActiveSession.selector, owner, agent)
        );
        guard.revokeSession(agent);
        vm.stopPrank();
    }

    function test_GuardianRevokeSession_KillsAnySession() public {
        _readyVault();
        vm.expectEmit(true, true, true, true, address(guard));
        emit AevumPayGuard.SessionRevoked(owner, agent, 1, guardian, uint64(T0), 0);
        guard.guardianRevokeSession(owner, agent);

        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.SessionWasRevoked.selector, owner, agent, T0)
        );
        guard.executeAgentPayment(owner, recipient, 1 * UNIT, "invoice");
    }

    function test_GuardianRevokeSession_RevertsForNonGuardian() public {
        _readyVault();
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(AevumPayGuard.NotGuardian.selector, stranger));
        guard.guardianRevokeSession(owner, agent);
    }

    // ====================================================================================
    // 9. Pause
    // ====================================================================================

    function test_Pause_BlocksAgentPayments() public {
        _readyVault();
        guard.setPaused(true);

        assertTrue(guard.paused());
        vm.prank(agent);
        vm.expectRevert(AevumPayGuard.ContractPaused.selector);
        guard.executeAgentPayment(owner, recipient, 1 * UNIT, "invoice");
    }

    function test_Pause_CanBeLifted() public {
        _readyVault();
        guard.setPaused(true);
        guard.setPaused(false);
        _pay(5 * UNIT, "after unpause");
        assertEq(token.balanceOf(recipient), 5 * UNIT);
    }

    function test_Pause_EmitsAndIsGuardianOnly() public {
        vm.expectEmit(true, true, true, true, address(guard));
        emit AevumPayGuard.PauseStatusChanged(guardian, true, T0);
        guard.setPaused(true);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(AevumPayGuard.NotGuardian.selector, stranger));
        guard.setPaused(false);
    }

    function test_Pause_DoesNotTouchLedgerOrFunds() public {
        _readyVault();
        guard.setPaused(true);
        assertEq(guard.vaultBalance(owner), 1000 * UNIT);
        _assertBooksBalance();
    }

    // ====================================================================================
    // 10. Guardian handover
    // ====================================================================================

    function test_Guardian_TwoStepHandover() public {
        address next = makeAddr("nextGuardian");

        vm.expectEmit(true, true, true, true, address(guard));
        emit AevumPayGuard.GuardianTransferStarted(guardian, next);
        guard.transferGuardian(next);
        assertEq(guard.pendingGuardian(), next);
        assertEq(guard.guardian(), guardian); // not yet active

        vm.prank(next);
        guard.acceptGuardian();

        assertEq(guard.guardian(), next);
        assertEq(guard.pendingGuardian(), address(0));

        // The old guardian has lost its powers.
        vm.expectRevert(abi.encodeWithSelector(AevumPayGuard.NotGuardian.selector, guardian));
        guard.setPaused(true);

        vm.prank(next);
        guard.setPaused(true);
        assertTrue(guard.paused());
    }

    function test_Guardian_AcceptRevertsForNonPending() public {
        address next = makeAddr("nextGuardian");
        guard.transferGuardian(next);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(AevumPayGuard.GuardianNotPending.selector, stranger));
        guard.acceptGuardian();
    }

    function test_Guardian_TransferRevertsToZeroAndForNonGuardian() public {
        vm.expectRevert(AevumPayGuard.ZeroAddress.selector);
        guard.transferGuardian(address(0));

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(AevumPayGuard.NotGuardian.selector, stranger));
        guard.transferGuardian(stranger);
    }

    // ====================================================================================
    // 11. Rolling 24h window — exact, not a fixed calendar day
    // ====================================================================================

    function test_RollingWindow_ResetsAfterFullDay() public {
        _readyVaultLong(); // 100 per-tx, 200 daily, 7 day session
        _pay(100 * UNIT, "day 0 a");
        _pay(100 * UNIT, "day 0 b");
        assertEq(guard.remainingDailyAllowance(owner, agent), 0);

        vm.warp(T0 + DAY); // both records are now exactly 24h old -> out of the window
        assertEq(guard.spendInRollingWindow(owner, agent), 0);
        _pay(100 * UNIT, "day 1 a");
        assertEq(guard.spendInRollingWindow(owner, agent), 100 * UNIT);
    }

    function test_RollingWindow_IsSlidingNotTumbling() public {
        _readyVaultLong(); // 100 per-tx, 200 daily, 7 day session

        _pay(60 * UNIT, "t0"); // t0
        assertEq(guard.spendInRollingWindow(owner, agent), 60 * UNIT);

        vm.warp(T0 + 12 hours);
        _pay(40 * UNIT, "t+12h"); // window holds 60 + 40 = 100
        assertEq(guard.spendInRollingWindow(owner, agent), 100 * UNIT);

        vm.warp(T0 + 24 hours + 1); // the t0 record has aged out, the t+12h record has not
        assertEq(guard.spendInRollingWindow(owner, agent), 40 * UNIT);

        _pay(60 * UNIT, "t+24h"); // 40 + 60 = 100, still under the 200 cap
        assertEq(guard.spendInRollingWindow(owner, agent), 100 * UNIT);

        _pay(100 * UNIT, "t+24h b"); // exactly at the 200 cap
        assertEq(guard.spendInRollingWindow(owner, agent), 200 * UNIT);

        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(
                AevumPayGuard.ExceedsDailyCap.selector, 200 * UNIT, 1 * UNIT, 200 * UNIT
            )
        );
        guard.executeAgentPayment(owner, recipient, 1 * UNIT, "t+24h c");
    }

    function test_RollingWindow_PrunedCounterMatchesRawRecords() public {
        _readyVaultLong();
        _pay(70 * UNIT, "a");
        vm.warp(T0 + DAY / 2);
        _pay(30 * UNIT, "b");
        vm.warp(T0 + DAY + 1);
        _pay(10 * UNIT, "c"); // forces a prune of the first record

        (,,, uint256 spentInWindow,,,,,) = _session();
        assertEq(spentInWindow, 40 * UNIT);
        assertEq(guard.spendInRollingWindow(owner, agent), 40 * UNIT);
        assertEq(guard.remainingDailyAllowance(owner, agent), 160 * UNIT);
    }

    // ====================================================================================
    // 12. Hostile token behaviour: upgrades, donations, reentrancy
    // ====================================================================================

    function test_HostileToken_FeeOnTransferPaymentReverts() public {
        _readyVault();
        token.setFeeBips(100); // the token starts skimming 1%

        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(
                AevumPayGuard.UnexpectedTokenDelta.selector, 10 * UNIT, 9_900_000
            )
        );
        guard.executeAgentPayment(owner, recipient, 10 * UNIT, "invoice");

        assertEq(token.balanceOf(recipient), 0);
        assertEq(guard.vaultBalance(owner), 1000 * UNIT); // ledger untouched by the failed attempt
    }

    function test_HostileToken_DonationDoesNotCreateSpendableBalance() public {
        _readyVault();
        token.mint(address(guard), 5000 * UNIT); // someone donates straight to the vault

        assertEq(guard.vaultSurplus(), int256(5000 * UNIT));
        assertEq(guard.vaultBalance(owner), 1000 * UNIT);

        // Caps and balances are still measured on the internal ledger only.
        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.ExceedsMaxPerTx.selector, 1001 * UNIT, 100 * UNIT)
        );
        guard.executeAgentPayment(owner, recipient, 1001 * UNIT, "drain attempt");

        _pay(100 * UNIT, "normal spend");
        assertEq(guard.vaultSurplus(), int256(5000 * UNIT));
        assertEq(guard.vaultBalance(owner), 900 * UNIT);
    }

    function test_HostileToken_ReentrancyThroughTransferIsBlocked() public {
        _readyVault();

        bytes memory nested = abi.encodeCall(
            AevumPayGuard.executeAgentPayment, (owner, recipient2, 1 * UNIT, "nested")
        );
        token.setHook(address(guard), nested);

        _pay(10 * UNIT, "outer");

        assertFalse(token.lastHookSucceeded(), "nested call must be rejected");
        assertEq(
            bytes32(token.lastHookReturnData()),
            bytes32(AevumPayGuard.Reentrancy.selector),
            "expected the reentrancy guard to fire"
        );
        assertEq(token.balanceOf(recipient), 10 * UNIT);
        assertEq(token.balanceOf(recipient2), 0);
        _assertBooksBalance();
    }

    function test_HostileToken_ReentrancyThroughDepositIsBlocked() public {
        _readyVault();

        bytes memory nested = abi.encodeCall(AevumPayGuard.deposit, (1 * UNIT));
        token.setHook(address(guard), nested);

        _deposit(5 * UNIT);

        assertFalse(token.lastHookSucceeded());
        assertEq(bytes32(token.lastHookReturnData()), bytes32(AevumPayGuard.Reentrancy.selector));
        assertEq(guard.vaultBalance(owner), 1005 * UNIT);
    }

    // ====================================================================================
    // 13. previewPayment — the same checks, read-only
    // ====================================================================================

    function test_PreviewPayment_ReportsEveryRejection() public {
        _deposit(100 * UNIT);
        _openSession(50 * UNIT, 80 * UNIT, 1 days);

        (bool usable, string memory reason) =
            guard.previewPayment(owner, agent, recipient, 10 * UNIT);
        assertFalse(usable);
        assertEq(reason, "recipient-not-allowed");

        _allow(recipient, true);
        (usable, reason) = guard.previewPayment(owner, agent, recipient, 10 * UNIT);
        assertTrue(usable);
        assertEq(reason, "");

        (usable, reason) = guard.previewPayment(owner, agent, recipient, 0);
        assertFalse(usable);
        assertEq(reason, "zero-amount");

        (usable, reason) = guard.previewPayment(owner, agent, recipient, 51 * UNIT);
        assertFalse(usable);
        assertEq(reason, "max-per-tx");

        _pay(50 * UNIT, "a");
        _pay(30 * UNIT, "b"); // 80 spent, 20 left in the vault
        assertEq(guard.vaultBalance(owner), 20 * UNIT);

        (usable, reason) = guard.previewPayment(owner, agent, recipient, 21 * UNIT);
        assertFalse(usable);
        assertEq(reason, "insufficient-vault-balance");

        (usable, reason) = guard.previewPayment(owner, agent, recipient, 1 * UNIT);
        assertFalse(usable);
        assertEq(reason, "daily-cap");

        guard.setPaused(true);
        (usable, reason) = guard.previewPayment(owner, agent, recipient, 1 * UNIT);
        assertFalse(usable);
        assertEq(reason, "paused");
    }

    function test_PreviewPayment_ReportsExpiryAndRevocation() public {
        _readyVault();
        vm.warp(T0 + 2 days);
        (, string memory reason) = guard.previewPayment(owner, agent, recipient, 1 * UNIT);
        assertEq(reason, "expired");

        vm.prank(owner);
        guard.revokeSession(agent);
        (, reason) = guard.previewPayment(owner, agent, recipient, 1 * UNIT);
        assertEq(reason, "revoked");

        (, reason) = guard.previewPayment(owner, stranger, recipient, 1 * UNIT);
        assertEq(reason, "no-session");
    }

    // ====================================================================================
    // 14. Fuzz: invariants that must hold for arbitrary amounts and timings
    // ====================================================================================

    function testFuzz_DepositWithdrawRoundTrip(uint96 rawAmount) public {
        uint256 amount = bound(uint256(rawAmount), 1, FUNDING);

        _deposit(amount);
        assertEq(guard.vaultBalance(owner), amount);
        _assertBooksBalance();

        vm.prank(owner);
        guard.withdraw(amount);
        assertEq(guard.vaultBalance(owner), 0);
        assertEq(guard.totalVaultLiability(), 0);
        assertEq(token.balanceOf(owner), FUNDING);
        _assertBooksBalance();
    }

    function testFuzz_PaymentWithinCapsNeverBreaksBooks(uint96 rawAmount, uint32 warpBy) public {
        _readyVaultLong();
        uint256 amount = bound(uint256(rawAmount), 1, 100 * UNIT);
        uint256 elapsed = bound(uint256(warpBy), 0, 3 days);

        vm.warp(T0 + elapsed);
        _pay(amount, "fuzz");

        assertEq(token.balanceOf(recipient), amount);
        assertEq(guard.vaultBalance(owner), 1000 * UNIT - amount);
        assertEq(guard.spendInRollingWindow(owner, agent), amount);
        _assertBooksBalance();
    }

    function testFuzz_DailyCapCannotBeExceeded(uint96 first, uint96 second) public {
        _readyVault();
        uint256 a = bound(uint256(first), 1, 100 * UNIT);
        uint256 b = bound(uint256(second), 1, 100 * UNIT);

        _pay(a, "one");
        if (a + b > 200 * UNIT) {
            vm.prank(agent);
            vm.expectRevert(
                abi.encodeWithSelector(AevumPayGuard.ExceedsDailyCap.selector, a, b, 200 * UNIT)
            );
            guard.executeAgentPayment(owner, recipient, b, "two");
        } else {
            _pay(b, "two");
            assertEq(guard.spendInRollingWindow(owner, agent), a + b);
        }
        assertLe(guard.spendInRollingWindow(owner, agent), 200 * UNIT);
        _assertBooksBalance();
    }

    function testFuzz_MaxPerTxIsAbsolute(uint96 rawAmount) public {
        _readyVault();
        uint256 amount = bound(uint256(rawAmount), 100 * UNIT + 1, 500 * UNIT);

        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(AevumPayGuard.ExceedsMaxPerTx.selector, amount, 100 * UNIT)
        );
        guard.executeAgentPayment(owner, recipient, amount, "over cap");
    }
}

// ==========================================================================================
// 15. Stateful invariant: whatever the sequence of operations, the books must stay exact
// ==========================================================================================

/// @dev Actor that hammers the vault with legal-but-arbitrary deposits, withdrawals and payments.
contract GuardHandler is Test {
    AevumPayGuard public immutable guard;
    MockERC20 public immutable token;
    address public immutable owner;
    address public immutable agent;
    address public immutable recipient;

    constructor(
        AevumPayGuard guard_,
        MockERC20 token_,
        address owner_,
        address agent_,
        address recipient_
    ) {
        guard = guard_;
        token = token_;
        owner = owner_;
        agent = agent_;
        recipient = recipient_;
    }

    function deposit(uint256 amount) external {
        amount = bound(amount, 1, token.balanceOf(owner));
        vm.prank(owner);
        try guard.deposit(amount) { } catch { }
    }

    function withdraw(uint256 amount) external {
        amount = bound(amount, 1, guard.vaultBalance(owner) + 1);
        vm.prank(owner);
        try guard.withdraw(amount) { } catch { }
    }

    function pay(uint256 amount) external {
        amount = bound(amount, 1, guard.vaultBalance(owner) + 1);
        vm.prank(agent);
        try guard.executeAgentPayment(owner, recipient, amount, "invariant") { } catch { }
    }

    function advanceTime(uint256 seconds_) external {
        vm.warp(block.timestamp + bound(seconds_, 1, 2 days));
    }
}

/// forge-config: default.invariant.runs = 24
/// forge-config: default.invariant.depth = 30
contract AevumPayGuardInvariantTest is Test {
    MockERC20 internal token;
    AevumPayGuard internal guard;
    GuardHandler internal handler;

    address internal owner;
    address internal agent;
    address internal recipient;

    function setUp() public {
        vm.warp(1_700_000_000);
        token = new MockERC20("Mock tUSD8", "tUSD8", 6);
        guard = new AevumPayGuard(address(token));

        owner = makeAddr("owner");
        agent = makeAddr("agent");
        recipient = makeAddr("recipient");

        token.mint(owner, 2_000_000 * 1e6);
        vm.startPrank(owner);
        token.approve(address(guard), type(uint256).max);
        guard.deposit(1_000_000 * 1e6);
        guard.createSession(agent, 5000 * 1e6, 20_000 * 1e6, 7 days);
        guard.setRecipientAllowed(recipient, true);
        vm.stopPrank();

        handler = new GuardHandler(guard, token, owner, agent, recipient);
        targetContract(address(handler));
    }

    /// @notice The vault never owes more than it holds, and never holds more than it owes.
    function invariant_BooksAreExactlyBalanced() public view {
        assertEq(guard.vaultSurplus(), 0, "surplus drifted");
        assertEq(token.balanceOf(address(guard)), guard.totalVaultLiability());
        assertEq(guard.vaultBalance(owner), guard.totalVaultLiability());
    }

    /// @notice No session can ever spend past its per-tx cap or its rolling 24h cap.
    function invariant_CapsAreNeverBreached() public view {
        (uint256 maxPerTx, uint256 dailyCap,,,,,,,) = guard.sessions(owner, agent);
        assertLe(guard.spendInRollingWindow(owner, agent), dailyCap);
        assertGt(maxPerTx, 0);
        assertLe(dailyCap, guard.MAX_DAILY_CAP_CEILING());
    }
}
