// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/// A wallet an AI agent can spend from, with rules the agent cannot change.
///
/// Rules on every payment: approved payees only, a daily cap across everyone,
/// a weekly limit per payee. Invoice payments must also be signed by the payee
/// and can only be paid once.
///
/// What the agent can do:      pay now, schedule a payment, cancel a scheduled
///                             payment, propose a new payee, propose a
///                             recurring payment, run a recurring payment.
/// What only the owner can do: approve or remove payees, approve proposals and
///                             recurring payments, change limits, withdraw.
contract AgentWallet is EIP712 {
    using SafeERC20 for IERC20;

    bytes32 public constant INVOICE_TYPEHASH =
        keccak256("Invoice(address payee,uint256 amount,bytes32 invoiceId)");

    IERC20 public immutable token;
    address public immutable owner;
    address public agent;

    uint256 public dailyCap;
    uint256 public spentToday;
    uint256 public currentDay;

    /// Every scheduled payment waits at least this long, so the owner has time to cancel it.
    uint256 public minDelay;

    struct Payee {
        bool approved;
        uint256 weeklyLimit;
        uint256 spentThisWeek;
        uint256 week;
    }

    enum Status { None, Pending, Executed, Cancelled }

    struct Scheduled {
        address payee;
        uint256 amount;
        bytes32 invoiceId;
        uint256 notBefore;
        Status status;
    }

    struct Recurring {
        address payee;
        uint256 amount;
        uint256 interval;
        uint256 nextDue;
        bool approved; // by the owner
        bool active;
    }

    mapping(address => Payee) public payees;
    mapping(bytes32 => bool) public paid; // keccak256(payee, invoiceId) => paid or scheduled
    mapping(address => bool) public proposed; // addresses the agent has proposed as payees

    Scheduled[] public scheduled;
    Recurring[] public recurring;

    event PayeeAdded(address indexed payee, uint256 weeklyLimit);
    event PayeeRemoved(address indexed payee);
    event PayeeProposed(address indexed payee, string name, string reason);
    event ProposalRejected(address indexed payee);
    event Paid(address indexed payee, uint256 amount, bytes32 indexed invoiceId);
    event PaymentScheduled(uint256 indexed id, address indexed payee, uint256 amount, bytes32 invoiceId, uint256 notBefore);
    event PaymentCancelled(uint256 indexed id, address by);
    event RecurringProposed(uint256 indexed id, address indexed payee, uint256 amount, uint256 interval);
    event RecurringApproved(uint256 indexed id);
    event RecurringCancelled(uint256 indexed id, address by);
    event RecurringPaid(uint256 indexed id, address indexed payee, uint256 amount);
    event AgentChanged(address indexed newAgent);
    event DailyCapChanged(uint256 newCap);
    event MinDelayChanged(uint256 newDelay);

    error NotOwner();
    error NotAgent();
    error NotOwnerOrAgent();
    error ZeroAmount();
    error LengthMismatch();
    error NotApproved(address payee);
    error AlreadyApproved(address payee);
    error NotProposed(address payee);
    error AlreadyPaid(address payee, bytes32 invoiceId);
    error BadSignature();
    error OverDailyCap(uint256 requested, uint256 remaining);
    error OverWeeklyLimit(address payee, uint256 requested, uint256 remaining);
    error UnknownId(uint256 id);
    error NotPending(uint256 id);
    error TooEarly(uint256 notBefore);
    error BadInterval();
    error RecurringNotApproved(uint256 id);
    error RecurringInactive(uint256 id);

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier onlyAgent() {
        if (msg.sender != agent) revert NotAgent();
        _;
    }

    modifier onlyOwnerOrAgent() {
        if (msg.sender != owner && msg.sender != agent) revert NotOwnerOrAgent();
        _;
    }

    constructor(IERC20 _token, address _agent, uint256 _dailyCap, uint256 _minDelay) EIP712("AgentWallet", "1") {
        token = _token;
        owner = msg.sender;
        agent = _agent;
        dailyCap = _dailyCap;
        minDelay = _minDelay;
    }

    // ================= owner functions =================

    function addPayees(address[] calldata people, uint256[] calldata weeklyLimits) external onlyOwner {
        if (people.length != weeklyLimits.length) revert LengthMismatch();
        for (uint256 i = 0; i < people.length; i++) {
            _approve(people[i], weeklyLimits[i]);
        }
    }

    function removePayee(address person) external onlyOwner {
        payees[person].approved = false;
        emit PayeeRemoved(person);
    }

    function approveProposal(address person, uint256 weeklyLimit) external onlyOwner {
        if (!proposed[person]) revert NotProposed(person);
        proposed[person] = false;
        _approve(person, weeklyLimit);
    }

    function rejectProposal(address person) external onlyOwner {
        if (!proposed[person]) revert NotProposed(person);
        proposed[person] = false;
        emit ProposalRejected(person);
    }

    function approveRecurring(uint256 id) external onlyOwner {
        Recurring storage r = _recurring(id);
        if (!r.active) revert RecurringInactive(id);
        r.approved = true;
        r.nextDue = block.timestamp;
        emit RecurringApproved(id);
    }

    function setAgent(address newAgent) external onlyOwner {
        agent = newAgent;
        emit AgentChanged(newAgent);
    }

    function setDailyCap(uint256 newCap) external onlyOwner {
        dailyCap = newCap;
        emit DailyCapChanged(newCap);
    }

    function setMinDelay(uint256 newDelay) external onlyOwner {
        minDelay = newDelay;
        emit MinDelayChanged(newDelay);
    }

    function withdraw(address to, uint256 amount) external onlyOwner {
        token.safeTransfer(to, amount);
    }

    // ================= agent: pay an invoice now =================

    function pay(address payee, uint256 amount, bytes32 invoiceId, bytes calldata sig) external onlyAgent {
        _useInvoice(payee, amount, invoiceId, sig);
        _spend(payee, amount);
        emit Paid(payee, amount, invoiceId);
    }

    // ================= agent: scheduled payments =================

    /// Checks the invoice now and reserves it, so it can't be paid or scheduled twice.
    /// The limits are checked when the payment actually runs.
    function schedulePayment(address payee, uint256 amount, bytes32 invoiceId, bytes calldata sig, uint256 notBefore)
        external
        onlyAgent
        returns (uint256 id)
    {
        _useInvoice(payee, amount, invoiceId, sig);
        uint256 earliest = block.timestamp + minDelay;
        if (notBefore < earliest) notBefore = earliest;
        id = scheduled.length;
        scheduled.push(Scheduled(payee, amount, invoiceId, notBefore, Status.Pending));
        emit PaymentScheduled(id, payee, amount, invoiceId, notBefore);
    }

    function executeScheduled(uint256 id) external onlyOwnerOrAgent {
        if (id >= scheduled.length) revert UnknownId(id);
        Scheduled storage s = scheduled[id];
        if (s.status != Status.Pending) revert NotPending(id);
        if (block.timestamp < s.notBefore) revert TooEarly(s.notBefore);
        if (!payees[s.payee].approved) revert NotApproved(s.payee); // owner may have removed them since
        s.status = Status.Executed;
        _spend(s.payee, s.amount);
        emit Paid(s.payee, s.amount, s.invoiceId);
    }

    /// Owner or agent can cancel a pending payment. The invoice is released so it can be paid later.
    function cancelScheduled(uint256 id) external onlyOwnerOrAgent {
        if (id >= scheduled.length) revert UnknownId(id);
        Scheduled storage s = scheduled[id];
        if (s.status != Status.Pending) revert NotPending(id);
        s.status = Status.Cancelled;
        paid[keccak256(abi.encode(s.payee, s.invoiceId))] = false;
        emit PaymentCancelled(id, msg.sender);
    }

    // ================= agent: proposals =================

    /// The agent can suggest a new payee. Nothing can be paid to them until the owner approves.
    function proposePayee(address person, string calldata name, string calldata reason) external onlyAgent {
        if (payees[person].approved) revert AlreadyApproved(person);
        proposed[person] = true;
        emit PayeeProposed(person, name, reason);
    }

    /// The agent can suggest a recurring payment. It does nothing until the owner approves it.
    function proposeRecurring(address payee, uint256 amount, uint256 interval) external onlyAgent returns (uint256 id) {
        if (amount == 0) revert ZeroAmount();
        if (interval < 1 days) revert BadInterval();
        id = recurring.length;
        recurring.push(Recurring(payee, amount, interval, 0, false, true));
        emit RecurringProposed(id, payee, amount, interval);
    }

    /// Pays one instalment if it is approved and due. Each instalment still has to fit the limits.
    function runRecurring(uint256 id) external onlyOwnerOrAgent {
        Recurring storage r = _recurring(id);
        if (!r.active) revert RecurringInactive(id);
        if (!r.approved) revert RecurringNotApproved(id);
        if (block.timestamp < r.nextDue) revert TooEarly(r.nextDue);
        if (!payees[r.payee].approved) revert NotApproved(r.payee);
        r.nextDue += r.interval;
        _spend(r.payee, r.amount);
        emit RecurringPaid(id, r.payee, r.amount);
        emit Paid(r.payee, r.amount, bytes32(0));
    }

    function cancelRecurring(uint256 id) external onlyOwnerOrAgent {
        Recurring storage r = _recurring(id);
        if (!r.active) revert RecurringInactive(id);
        r.active = false;
        emit RecurringCancelled(id, msg.sender);
    }

    // ================= views =================

    function scheduledCount() external view returns (uint256) {
        return scheduled.length;
    }

    function recurringCount() external view returns (uint256) {
        return recurring.length;
    }

    /// The hash a payee signs for an invoice (EIP-712).
    function invoiceDigest(address payee, uint256 amount, bytes32 invoiceId) public view returns (bytes32) {
        return _hashTypedDataV4(keccak256(abi.encode(INVOICE_TYPEHASH, payee, amount, invoiceId)));
    }

    // ================= internal =================

    function _approve(address person, uint256 weeklyLimit) internal {
        payees[person].approved = true;
        payees[person].weeklyLimit = weeklyLimit;
        emit PayeeAdded(person, weeklyLimit);
    }

    function _recurring(uint256 id) internal view returns (Recurring storage) {
        if (id >= recurring.length) revert UnknownId(id);
        return recurring[id];
    }

    /// Invoice checks: amount, approved payee, not paid yet, signed by the payee. Marks it used.
    function _useInvoice(address payee, uint256 amount, bytes32 invoiceId, bytes calldata sig) internal {
        if (amount == 0) revert ZeroAmount();
        if (!payees[payee].approved) revert NotApproved(payee);

        bytes32 paidKey = keccak256(abi.encode(payee, invoiceId));
        if (paid[paidKey]) revert AlreadyPaid(payee, invoiceId);

        if (ECDSA.recover(invoiceDigest(payee, amount, invoiceId), sig) != payee) revert BadSignature();

        paid[paidKey] = true;
    }

    /// Limit checks, then the transfer. Every way money leaves the wallet goes through here.
    function _spend(address payee, uint256 amount) internal {
        uint256 today = block.timestamp / 1 days;
        if (today != currentDay) {
            currentDay = today;
            spentToday = 0;
        }
        if (spentToday + amount > dailyCap) revert OverDailyCap(amount, dailyCap - spentToday);

        Payee storage p = payees[payee];
        uint256 week = block.timestamp / 1 weeks;
        if (week != p.week) {
            p.week = week;
            p.spentThisWeek = 0;
        }
        if (p.spentThisWeek + amount > p.weeklyLimit) {
            revert OverWeeklyLimit(payee, amount, p.weeklyLimit - p.spentThisWeek);
        }

        spentToday += amount;
        p.spentThisWeek += amount;
        token.safeTransfer(payee, amount);
    }
}
