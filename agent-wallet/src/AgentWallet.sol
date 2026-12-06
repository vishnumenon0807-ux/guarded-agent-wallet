// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/// A wallet an AI agent can spend from, with rules the agent cannot change.
/// Stage 1 rules: approved payees only, a daily cap across everyone,
/// a weekly limit per payee, invoices signed by the payee, no double payment.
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

    struct Payee {
        bool approved;
        uint256 weeklyLimit;
        uint256 spentThisWeek;
        uint256 week;
    }

    mapping(address => Payee) public payees;
    mapping(bytes32 => bool) public paid; // keccak256(payee, invoiceId) => paid?

    event PayeeAdded(address indexed payee, uint256 weeklyLimit);
    event PayeeRemoved(address indexed payee);
    event Paid(address indexed payee, uint256 amount, bytes32 indexed invoiceId);
    event AgentChanged(address indexed newAgent);
    event DailyCapChanged(uint256 newCap);

    error NotOwner();
    error NotAgent();
    error ZeroAmount();
    error LengthMismatch();
    error NotApproved(address payee);
    error AlreadyPaid(address payee, bytes32 invoiceId);
    error BadSignature();
    error OverDailyCap(uint256 requested, uint256 remaining);
    error OverWeeklyLimit(address payee, uint256 requested, uint256 remaining);

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier onlyAgent() {
        if (msg.sender != agent) revert NotAgent();
        _;
    }

    constructor(IERC20 _token, address _agent, uint256 _dailyCap) EIP712("AgentWallet", "1") {
        token = _token;
        owner = msg.sender;
        agent = _agent;
        dailyCap = _dailyCap;
    }

    // ---------- owner functions ----------

    function addPayees(address[] calldata people, uint256[] calldata weeklyLimits) external onlyOwner {
        if (people.length != weeklyLimits.length) revert LengthMismatch();
        for (uint256 i = 0; i < people.length; i++) {
            payees[people[i]].approved = true;
            payees[people[i]].weeklyLimit = weeklyLimits[i];
            emit PayeeAdded(people[i], weeklyLimits[i]);
        }
    }

    function removePayee(address person) external onlyOwner {
        payees[person].approved = false;
        emit PayeeRemoved(person);
    }

    function setAgent(address newAgent) external onlyOwner {
        agent = newAgent;
        emit AgentChanged(newAgent);
    }

    function setDailyCap(uint256 newCap) external onlyOwner {
        dailyCap = newCap;
        emit DailyCapChanged(newCap);
    }

    function withdraw(address to, uint256 amount) external onlyOwner {
        token.safeTransfer(to, amount);
    }

    // ---------- agent function ----------

    function pay(address payee, uint256 amount, bytes32 invoiceId, bytes calldata sig) external onlyAgent {
        if (amount == 0) revert ZeroAmount();

        Payee storage p = payees[payee];
        if (!p.approved) revert NotApproved(payee);

        bytes32 paidKey = keccak256(abi.encode(payee, invoiceId));
        if (paid[paidKey]) revert AlreadyPaid(payee, invoiceId);

        // The payee must have signed exactly this payee + amount + invoiceId.
        if (ECDSA.recover(invoiceDigest(payee, amount, invoiceId), sig) != payee) revert BadSignature();

        // Daily cap across all payees. Resets at each UTC day boundary.
        uint256 today = block.timestamp / 1 days;
        if (today != currentDay) {
            currentDay = today;
            spentToday = 0;
        }
        if (spentToday + amount > dailyCap) revert OverDailyCap(amount, dailyCap - spentToday);

        // Weekly limit per payee.
        uint256 week = block.timestamp / 1 weeks;
        if (week != p.week) {
            p.week = week;
            p.spentThisWeek = 0;
        }
        if (p.spentThisWeek + amount > p.weeklyLimit) {
            revert OverWeeklyLimit(payee, amount, p.weeklyLimit - p.spentThisWeek);
        }

        paid[paidKey] = true;
        spentToday += amount;
        p.spentThisWeek += amount;

        token.safeTransfer(payee, amount);
        emit Paid(payee, amount, invoiceId);
    }

    /// The hash a payee signs for an invoice (EIP-712). Exposed so tests and
    /// off-chain code can check they build the same thing.
    function invoiceDigest(address payee, uint256 amount, bytes32 invoiceId) public view returns (bytes32) {
        return _hashTypedDataV4(keccak256(abi.encode(INVOICE_TYPEHASH, payee, amount, invoiceId)));
    }
}
