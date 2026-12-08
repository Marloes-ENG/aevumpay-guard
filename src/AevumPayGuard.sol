// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Minimal ERC-20 surface. AevumPay Guard deliberately depends on this and nothing
///         beyond it: no project-specific extensions, no upgrade hooks, no privileged mint or
///         burn reachable from this contract.
interface IERC20 {
    function totalSupply() external view returns (uint256);

    function balanceOf(address account) external view returns (uint256);

    function transfer(address to, uint256 amount) external returns (bool);

    function allowance(address owner, address spender) external view returns (uint256);

    function approve(address spender, uint256 amount) external returns (bool);

    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

/// @title  AevumPayGuard — agentic tUSD8 payment & allowance vault
/// @notice A vault that lets a human owner keep 6-decimal tUSD8 on deposit and delegate narrow,
///         time-boxed, revocable spending power to autonomous agents.
///
///         Security model in one paragraph: the vault keeps its own liability ledger
///         (`vaultBalance` / `totalVaultLiability`) and never infers a balance from
///         `tUSD8.balanceOf`. Every cap (`maxPerTx`, rolling 24h `dailyCap`) is enforced against
///         that internal ledger, so a later upgrade of the tUSD8 proxy, an unsolicited donation to
///         this address, or a rebasing/fee-on-transfer side effect can neither raise a cap nor
///         create spendable balance. Token decimals are snapshotted at deploy time and must be 6;
///         nothing here ever handles an 18-decimal amount, and native tQDAY is rejected outright
///         (it pays gas, it is never held or accounted for here).
///
///         Roles:
///           - guardian  : deployer-appointed contract admin. Can pause agent spend + deposits,
///                         force-revoke any session, and hand over the role. Cannot move funds,
///                         cannot create sessions, cannot edit anyone's allowlist.
///           - owner     : a depositor. Owns its own vault balance, sessions and allowlist.
///           - agent     : an address an owner gave a session to. Can only move that owner's tUSD8
///                         to allowlisted recipients, inside its caps and before expiry.
contract AevumPayGuard {
    // --------------------------------------------------------------------------------------
    // Types
    // --------------------------------------------------------------------------------------

    /// @notice Delegated spending authority granted by a vault owner to one agent.
    /// @dev    `active` is false from creation-time until createSession and false again after a
    ///         revoke; expiry is evaluated from `expiresAt` against `block.timestamp`.
    struct Session {
        uint256 maxPerTx;
        uint256 dailyCap;
        uint256 totalSpent;
        uint256 spentInWindow;
        uint64 createdAt;
        uint64 expiresAt;
        uint64 revokedAt;
        uint256 sessionId;
        bool active;
    }

    /// @notice One payment inside the rolling 24h window. Packed into a single storage slot.
    struct SpendRecord {
        uint64 timestamp;
        uint192 amount;
    }

    // --------------------------------------------------------------------------------------
    // Constants & immutables
    // --------------------------------------------------------------------------------------

    /// @notice All amounts in this contract are tUSD8 base units (6 decimals).
    uint8 public constant ACCOUNTING_DECIMALS = 6;

    /// @notice Length of the rolling spend window.
    uint256 public constant SPEND_WINDOW = 24 hours;

    /// @notice Hard floor on a session lifetime, so a session is never a no-op.
    uint64 public constant MIN_SESSION_DURATION = 60;

    /// @notice Hard ceiling on a session lifetime. A session cannot outlive this.
    uint64 public constant MAX_SESSION_DURATION = 30 days;

    /// @notice Defence in depth: no session may ever be created with a larger per-tx cap, even by
    ///         the owner of the vault, so one compromised owner key cannot pre-authorise a drain.
    uint256 public constant MAX_PER_TX_CEILING = 250_000e6;

    /// @notice Defence in depth: absolute ceiling on a session's rolling 24h cap.
    uint256 public constant MAX_DAILY_CAP_CEILING = 1_000_000e6;

    /// @notice The tUSD8 token this vault accounts in. Immutable: captured once at deploy.
    IERC20 public immutable stablecoin;

    /// @notice tUSD8 decimals, read from the token once at deploy and then fixed forever.
    uint8 public immutable stablecoinDecimals;

    // --------------------------------------------------------------------------------------
    // Storage
    // --------------------------------------------------------------------------------------

    /// @notice Contract admin (pause + emergency revoke). Not a fund-custody role.
    address public guardian;

    /// @notice Pending guardian for the two-step handover.
    address public pendingGuardian;

    /// @notice When true, new deposits and all agent payments revert. Owner withdrawals stay open
    ///         on purpose: a pause must never trap a depositor's own funds.
    bool public paused;

    /// @notice Owner => spendable tUSD8, in the vault's own ledger. Never derived from balanceOf.
    mapping(address owner => uint256) public vaultBalance;

    /// @notice Sum of every `vaultBalance`. Kept in lockstep with deposits/withdrawals/payments.
    uint256 public totalVaultLiability;

    /// @notice Monotonic counter used for human-auditable session ids.
    uint256 public sessionCount;

    /// @notice Owner => agent => session.
    mapping(address owner => mapping(address agent => Session)) public sessions;

    /// @notice Owner => recipient => may receive the owner's agent payments.
    mapping(address owner => mapping(address recipient => bool)) public recipientAllowed;

    /// @dev Owner => agent => append-only log of payments, pruned from `_spendHead` as they age out.
    mapping(address owner => mapping(address agent => SpendRecord[])) private _spendLog;

    /// @dev Owner => agent => index of the oldest record still inside (or not yet pruned from) the
    ///      rolling window. Advanced on every prune; jumped forward when a new session is created.
    mapping(address owner => mapping(address agent => uint32)) private _spendHead;

    /// @dev Reentrancy mutex (1 = unlocked, 2 = entered).
    uint256 private _mutex = 1;

    // --------------------------------------------------------------------------------------
    // Events — every state transition is on-chain and indexable
    // --------------------------------------------------------------------------------------

    event Deposited(
        address indexed owner, uint256 amount, uint256 newVaultBalance, uint256 totalLiability
    );
    event Withdrawn(
        address indexed owner, uint256 amount, uint256 newVaultBalance, uint256 totalLiability
    );
    event SessionCreated(
        address indexed owner,
        address indexed agent,
        uint256 indexed sessionId,
        uint256 maxPerTx,
        uint256 dailyCap,
        uint64 createdAt,
        uint64 expiresAt
    );
    event SessionRevoked(
        address indexed owner,
        address indexed agent,
        uint256 indexed sessionId,
        address revokedBy,
        uint64 revokedAt,
        uint256 totalSpent
    );
    event RecipientAllowedSet(
        address indexed owner, address indexed recipient, bool allowed, uint256 changedAt
    );
    event AgentPaymentExecuted(
        address indexed owner,
        address indexed agent,
        address indexed recipient,
        uint256 amount,
        uint256 spentInWindow,
        uint256 sessionId,
        bytes32 invoiceRefHash,
        string invoiceRef
    );
    event PauseStatusChanged(address indexed by, bool paused, uint256 changedAt);
    event GuardianTransferStarted(address indexed current, address indexed pending);
    event GuardianTransferred(address indexed previous, address indexed current);

    // --------------------------------------------------------------------------------------
    // Errors
    // --------------------------------------------------------------------------------------

    error ZeroAmount();
    error ZeroAddress();
    error NotGuardian(address caller);
    error NotSessionOwner(address caller, address owner);
    error InvalidAgent(address agent, address owner);
    error InvalidRecipient(address recipient);
    error InvalidSessionParams();
    error InvalidSessionDuration(uint64 durationSeconds);
    error InvalidStablecoinDecimals(uint256 reported);
    error SessionCapAboveCeiling(uint256 requested, uint256 ceiling);
    error SessionAlreadyActive(address agent, uint64 expiresAt);
    error NoActiveSession(address owner, address agent);
    error SessionWasRevoked(address owner, address agent, uint64 revokedAt);
    error SessionExpired(address owner, address agent, uint64 expiresAt);
    error RecipientNotAllowed(address recipient);
    error ExceedsMaxPerTx(uint256 amount, uint256 maxPerTx);
    error ExceedsDailyCap(uint256 alreadySpent, uint256 amount, uint256 dailyCap);
    error InsufficientVaultBalance(address owner, uint256 requested, uint256 available);
    error ContractPaused();
    error TokenCallFailed();
    error TokenReturnedFalse();
    error UnexpectedTokenDelta(uint256 expected, uint256 actual);
    error NativeTokenNotAccepted();
    error Reentrancy();
    error GuardianNotPending(address caller);

    // --------------------------------------------------------------------------------------
    // Modifiers
    // --------------------------------------------------------------------------------------

    modifier nonReentrant() {
        if (_mutex != 1) revert Reentrancy();
        _mutex = 2;
        _;
        _mutex = 1;
    }

    modifier onlyGuardian() {
        if (msg.sender != guardian) revert NotGuardian(msg.sender);
        _;
    }

    // --------------------------------------------------------------------------------------
    // Construction
    // --------------------------------------------------------------------------------------

    /// @param stablecoin_ tUSD8 address, e.g. 0x456569838f1d43009A91ebA4263147Afd7233483.
    constructor(address stablecoin_) {
        if (stablecoin_ == address(0)) revert ZeroAddress();
        stablecoin = IERC20(stablecoin_);

        // Snapshot the decimals once. A proxy upgrade that later reports something else cannot
        // change how this vault interprets an amount: 1 unit is always 1e-6 tUSD8 here.
        (bool ok, bytes memory data) = stablecoin_.staticcall(abi.encodeWithSignature("decimals()"));
        if (!ok || data.length < 32) revert TokenCallFailed();
        uint256 dec = abi.decode(data, (uint256));
        if (dec != ACCOUNTING_DECIMALS) revert InvalidStablecoinDecimals(dec);
        // cast is safe: `dec` was just required to equal 6
        // forge-lint: disable-next-line(unsafe-typecast)
        stablecoinDecimals = uint8(dec);

        guardian = msg.sender;
        emit GuardianTransferred(address(0), msg.sender);
    }

    // --------------------------------------------------------------------------------------
    // Vault: deposits & withdrawals (owner path)
    // --------------------------------------------------------------------------------------

    /// @notice Pull `amount` tUSD8 from the caller into the vault and credit the caller's ledger.
    /// @dev    Requires the vault to receive exactly `amount`: a fee-on-transfer or rebasing token
    ///         (or a hostile proxy upgrade) makes the deposit revert rather than silently
    ///         minting liabilities the vault cannot honour.
    function deposit(uint256 amount) external nonReentrant {
        if (paused) revert ContractPaused();
        if (amount == 0) revert ZeroAmount();

        uint256 newBalance = vaultBalance[msg.sender] + amount;
        vaultBalance[msg.sender] = newBalance;
        totalVaultLiability += amount;

        emit Deposited(msg.sender, amount, newBalance, totalVaultLiability);

        // Last: read the tokens in. If the vault does not receive exactly `amount`, the whole
        // call (state and log included) reverts.
        _pullExact(msg.sender, amount);
    }

    /// @notice Return `amount` tUSD8 from the caller's own vault balance.
    /// @dev    Deliberately NOT blocked by `paused`: the guardian's pause exists to stop agent
    ///         outflows, never to hold a depositor's funds hostage.
    function withdraw(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();

        uint256 available = vaultBalance[msg.sender];
        if (available < amount) revert InsufficientVaultBalance(msg.sender, amount, available);

        uint256 newBalance = available - amount;
        vaultBalance[msg.sender] = newBalance;
        totalVaultLiability -= amount;

        emit Withdrawn(msg.sender, amount, newBalance, totalVaultLiability);

        _pushExact(msg.sender, amount);
    }

    // --------------------------------------------------------------------------------------
    // Owner: session & allowlist management
    // --------------------------------------------------------------------------------------

    /// @notice Grant `agent` a scoped, expiring allowance over the caller's vault balance.
    /// @param  agent          The autonomous spender.
    /// @param  maxPerTx       Ceiling on any single payment, in tUSD8 base units.
    /// @param  dailyCap       Ceiling on the rolling 24h total, in tUSD8 base units.
    /// @param  durationSeconds Lifetime of the session from now.
    /// @return sessionId      Monotonic id for audit trails and off-chain bookkeeping.
    /// @dev    An existing session must be revoked (or must have expired) before a replacement can
    ///         be created, so "who could spend what when" never silently changes under an agent.
    function createSession(
        address agent,
        uint256 maxPerTx,
        uint256 dailyCap,
        uint64 durationSeconds
    ) external returns (uint256 sessionId) {
        if (agent == address(0)) revert ZeroAddress();
        if (agent == msg.sender) revert InvalidAgent(agent, msg.sender);
        if (maxPerTx == 0 || dailyCap < maxPerTx) revert InvalidSessionParams();
        if (maxPerTx > MAX_PER_TX_CEILING) {
            revert SessionCapAboveCeiling(maxPerTx, MAX_PER_TX_CEILING);
        }
        if (dailyCap > MAX_DAILY_CAP_CEILING) {
            revert SessionCapAboveCeiling(dailyCap, MAX_DAILY_CAP_CEILING);
        }
        if (durationSeconds < MIN_SESSION_DURATION || durationSeconds > MAX_SESSION_DURATION) {
            revert InvalidSessionDuration(durationSeconds);
        }

        Session storage existing = sessions[msg.sender][agent];
        if (existing.active && uint256(existing.expiresAt) > block.timestamp) {
            revert SessionAlreadyActive(agent, existing.expiresAt);
        }

        sessionId = ++sessionCount;
        // cast is safe: unix seconds fit in uint64 for any foreseeable chain lifetime
        // forge-lint: disable-next-line(unsafe-typecast)
        uint64 createdAt = uint64(block.timestamp);
        uint64 expiresAt = createdAt + durationSeconds;

        // A new session starts with a clean spend window. Records from any earlier session stay
        // where they are but are orphaned: the head jumps past them and they are never counted
        // again, which also means pruning can never underflow the new session's counter.
        // cast is safe: the head index is bounded by payments appended, far below 2^32
        // forge-lint: disable-next-line(unsafe-typecast)
        _spendHead[msg.sender][agent] = uint32(_spendLog[msg.sender][agent].length);

        sessions[msg.sender][agent] = Session({
            maxPerTx: maxPerTx,
            dailyCap: dailyCap,
            totalSpent: 0,
            spentInWindow: 0,
            createdAt: createdAt,
            expiresAt: expiresAt,
            revokedAt: 0,
            sessionId: sessionId,
            active: true
        });

        emit SessionCreated(msg.sender, agent, sessionId, maxPerTx, dailyCap, createdAt, expiresAt);
    }

    /// @notice Instantly revoke the caller's session for `agent`. Effective in the same block.
    function revokeSession(address agent) external {
        _revoke(msg.sender, agent, msg.sender);
    }

    /// @notice Guardian emergency revoke of any owner/agent session.
    /// @dev    Cannot move a single token: revocation only ever removes spending power.
    function guardianRevokeSession(address owner, address agent) external onlyGuardian {
        _revoke(owner, agent, msg.sender);
    }

    /// @notice Allow or block `recipient` for the caller's agent payments.
    function setRecipientAllowed(address recipient, bool allowed) external {
        if (recipient == address(0)) revert ZeroAddress();
        if (recipient == address(this)) revert InvalidRecipient(recipient);

        recipientAllowed[msg.sender][recipient] = allowed;
        emit RecipientAllowedSet(msg.sender, recipient, allowed, block.timestamp);
    }

    // --------------------------------------------------------------------------------------
    // Agent: payment execution
    // --------------------------------------------------------------------------------------

    /// @notice Spend `amount` of `owner`'s vault balance to `recipient`, under the caller's session.
    /// @param  owner      Vault owner who created the session for msg.sender.
    /// @param  recipient  Payee. Must be on the owner's allowlist at call time.
    /// @param  amount     tUSD8 base units (6 decimals).
    /// @param  invoiceRef Free-form external invoice reference, hashed and emitted for audit.
    /// @return spentInWindow Rolling 24h spend for this session after the payment.
    /// @return remainingDaily Remaining allowance under `dailyCap` after the payment.
    function executeAgentPayment(
        address owner,
        address recipient,
        uint256 amount,
        string calldata invoiceRef
    ) external nonReentrant returns (uint256 spentInWindow, uint256 remainingDaily) {
        if (paused) revert ContractPaused();
        if (amount == 0) revert ZeroAmount();
        if (owner == address(0) || recipient == address(0)) revert ZeroAddress();
        if (recipient == address(this)) revert InvalidRecipient(recipient);

        Session storage s = sessions[owner][msg.sender];
        if (!s.active) {
            if (s.revokedAt != 0) revert SessionWasRevoked(owner, msg.sender, s.revokedAt);
            revert NoActiveSession(owner, msg.sender);
        }
        if (block.timestamp >= uint256(s.expiresAt)) {
            revert SessionExpired(owner, msg.sender, s.expiresAt);
        }
        if (!recipientAllowed[owner][recipient]) revert RecipientNotAllowed(recipient);
        if (amount > s.maxPerTx) revert ExceedsMaxPerTx(amount, s.maxPerTx);

        uint256 available = vaultBalance[owner];
        if (available < amount) revert InsufficientVaultBalance(owner, amount, available);

        // Rolling 24h window: drop every record that has aged out, then test the sum.
        _pruneExpired(owner, msg.sender, s);
        uint256 alreadySpent = s.spentInWindow;
        if (alreadySpent + amount > s.dailyCap) {
            revert ExceedsDailyCap(alreadySpent, amount, s.dailyCap);
        }

        spentInWindow = alreadySpent + amount;
        remainingDaily = s.dailyCap - spentInWindow;

        // Effects before interaction.
        s.spentInWindow = spentInWindow;
        s.totalSpent += amount;
        _spendLog[owner][msg.sender].push(
            // cast is safe: seconds fit uint64; a payment is capped at 250_000e6 base units
            // forge-lint: disable-next-line(unsafe-typecast)
            SpendRecord({ timestamp: uint64(block.timestamp), amount: uint192(amount) })
        );
        vaultBalance[owner] = available - amount;
        totalVaultLiability -= amount;

        emit AgentPaymentExecuted(
            owner,
            msg.sender,
            recipient,
            amount,
            spentInWindow,
            s.sessionId,
            keccak256(bytes(invoiceRef)),
            invoiceRef
        );

        // Interaction last, after the ledger, the spend record and the log entry are final.
        _pushExact(recipient, amount);
    }

    // --------------------------------------------------------------------------------------
    // Guardian: pause & role handover
    // --------------------------------------------------------------------------------------

    /// @notice Pause or unpause new deposits and all agent payments.
    function setPaused(bool paused_) external onlyGuardian {
        paused = paused_;
        emit PauseStatusChanged(msg.sender, paused_, block.timestamp);
    }

    /// @notice Start a two-step guardian handover.
    function transferGuardian(address newGuardian) external onlyGuardian {
        if (newGuardian == address(0)) revert ZeroAddress();
        pendingGuardian = newGuardian;
        emit GuardianTransferStarted(guardian, newGuardian);
    }

    /// @notice Complete a guardian handover (second step, called by the pending guardian).
    function acceptGuardian() external {
        if (msg.sender != pendingGuardian) revert GuardianNotPending(msg.sender);
        address previous = guardian;
        guardian = msg.sender;
        pendingGuardian = address(0);
        emit GuardianTransferred(previous, msg.sender);
    }

    // --------------------------------------------------------------------------------------
    // Views
    // --------------------------------------------------------------------------------------

    /// @notice Live rolling-24h spend for a session, computed from the raw records.
    /// @dev    `sessions(owner, agent).spentInWindow` is the last pruned value; this is authoritative.
    function spendInRollingWindow(address owner, address agent)
        public
        view
        returns (uint256 spent)
    {
        SpendRecord[] storage log = _spendLog[owner][agent];
        uint256 cutoff = block.timestamp > SPEND_WINDOW ? block.timestamp - SPEND_WINDOW : 0;
        uint256 head = _spendHead[owner][agent];
        for (uint256 i = head; i < log.length; ++i) {
            SpendRecord storage rec = log[i];
            if (uint256(rec.timestamp) > cutoff) spent += rec.amount;
        }
    }

    /// @notice How much this session may still spend in its current rolling window.
    function remainingDailyAllowance(address owner, address agent) public view returns (uint256) {
        Session storage s = sessions[owner][agent];
        uint256 spent = spendInRollingWindow(owner, agent);
        return spent >= s.dailyCap ? 0 : s.dailyCap - spent;
    }

    /// @notice True when `agent` can execute a payment for `owner` right now.
    function isSessionUsable(address owner, address agent) public view returns (bool) {
        Session storage s = sessions[owner][agent];
        return s.active && !paused && block.timestamp < uint256(s.expiresAt);
    }

    /// @notice Projected approval state of a payment, without moving anything.
    /// @return usable   Session can act right now.
    /// @return reason   Empty when usable, otherwise a short machine-readable tag.
    function previewPayment(address owner, address agent, address recipient, uint256 amount)
        external
        view
        returns (bool usable, string memory reason)
    {
        Session storage s = sessions[owner][agent];
        if (paused) return (false, "paused");
        if (!s.active) return (false, s.revokedAt != 0 ? "revoked" : "no-session");
        if (block.timestamp >= uint256(s.expiresAt)) return (false, "expired");
        if (!recipientAllowed[owner][recipient]) return (false, "recipient-not-allowed");
        if (amount == 0) return (false, "zero-amount");
        if (amount > s.maxPerTx) return (false, "max-per-tx");
        if (vaultBalance[owner] < amount) return (false, "insufficient-vault-balance");
        if (spendInRollingWindow(owner, agent) + amount > s.dailyCap) return (false, "daily-cap");
        return (true, "");
    }

    /// @notice tUSD8 held by this contract minus everything it owes depositors.
    /// @dev    Expected to be >= 0 at all times. A donation raises it; it can never be spent by a
    ///         session, because caps are measured against the internal ledger only.
    function vaultSurplus() external view returns (int256) {
        // cast is safe: supply is ~3.2e12 base units, many orders below int256 max
        // forge-lint: disable-next-line(unsafe-typecast)
        return int256(stablecoin.balanceOf(address(this))) - int256(totalVaultLiability);
    }

    // --------------------------------------------------------------------------------------
    // Internals
    // --------------------------------------------------------------------------------------

    /// @dev Shared revoke path for owners and the guardian.
    function _revoke(address owner, address agent, address by) private {
        Session storage s = sessions[owner][agent];
        if (!s.active) revert NoActiveSession(owner, agent);

        s.active = false;
        // cast is safe: unix seconds fit in uint64
        // forge-lint: disable-next-line(unsafe-typecast)
        s.revokedAt = uint64(block.timestamp);

        emit SessionRevoked(owner, agent, s.sessionId, by, s.revokedAt, s.totalSpent);
    }

    /// @dev Drop records that have left the rolling window and keep `spentInWindow` in step.
    function _pruneExpired(address owner, address agent, Session storage s) private {
        uint256 cutoff = block.timestamp > SPEND_WINDOW ? block.timestamp - SPEND_WINDOW : 0;
        SpendRecord[] storage log = _spendLog[owner][agent];
        uint256 head = _spendHead[owner][agent];
        uint256 length = log.length;
        uint256 spent = s.spentInWindow;

        while (head < length) {
            SpendRecord storage rec = log[head];
            if (uint256(rec.timestamp) > cutoff) break;
            spent -= rec.amount;
            unchecked {
                ++head;
            }
        }

        if (head != _spendHead[owner][agent]) {
            // cast is safe: the head index is bounded by payments appended, far below 2^32
            // forge-lint: disable-next-line(unsafe-typecast)
            _spendHead[owner][agent] = uint32(head);
            s.spentInWindow = spent;
        }
    }

    /// @dev Pull exactly `amount` in, verifying the vault's balance moved by exactly `amount`.
    function _pullExact(address from, uint256 amount) private {
        uint256 before = stablecoin.balanceOf(address(this));
        (bool ok, bytes memory data) = address(stablecoin)
            .call(abi.encodeCall(IERC20.transferFrom, (from, address(this), amount)));
        if (!ok) revert TokenCallFailed();
        if (data.length != 0 && !abi.decode(data, (bool))) revert TokenReturnedFalse();

        uint256 after_ = stablecoin.balanceOf(address(this));
        if (after_ != before + amount) revert UnexpectedTokenDelta(before + amount, after_);
    }

    /// @dev Push exactly `amount` out, verifying both ends of the transfer.
    function _pushExact(address to, uint256 amount) private {
        uint256 contractBefore = stablecoin.balanceOf(address(this));
        uint256 recipientBefore = stablecoin.balanceOf(to);

        (bool ok, bytes memory data) =
            address(stablecoin).call(abi.encodeCall(IERC20.transfer, (to, amount)));
        if (!ok) revert TokenCallFailed();
        if (data.length != 0 && !abi.decode(data, (bool))) revert TokenReturnedFalse();

        uint256 contractAfter = stablecoin.balanceOf(address(this));
        if (contractAfter != contractBefore - amount) {
            revert UnexpectedTokenDelta(contractBefore - amount, contractAfter);
        }
        uint256 recipientAfter = stablecoin.balanceOf(to);
        if (recipientAfter != recipientBefore + amount) {
            revert UnexpectedTokenDelta(recipientBefore + amount, recipientAfter);
        }
    }

    /// @dev tQDAY is the gas token. This vault never holds it, never accounts for it, and rejects
    ///      anyone who tries to send it here, so the two assets cannot be confused.
    receive() external payable {
        revert NativeTokenNotAccepted();
    }

    fallback() external payable {
        revert NativeTokenNotAccepted();
    }
}
