// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {AgentWallet} from "../src/AgentWallet.sol";
import {TestUSDC} from "../src/TestUSDC.sol";

contract AgentWalletTest is Test {
    uint256 constant USDC = 1e6; // 1 tUSDC with 6 decimals

    TestUSDC usdc;
    AgentWallet wallet;

    address owner = makeAddr("owner");
    address agent = makeAddr("agent");

    address ravi;
    uint256 raviKey;
    address raj;
    uint256 rajKey;
    address sita;
    uint256 sitaKey;
    address attacker;
    uint256 attackerKey;

    function setUp() public {
        (ravi, raviKey) = makeAddrAndKey("ravi");
        (raj, rajKey) = makeAddrAndKey("raj");
        (sita, sitaKey) = makeAddrAndKey("sita");
        (attacker, attackerKey) = makeAddrAndKey("attacker");

        usdc = new TestUSDC();

        vm.prank(owner);
        wallet = new AgentWallet(usdc, agent, 100 * USDC, 1 hours); // daily cap 100, scheduled payments wait 1 hour

        usdc.mint(address(wallet), 10_000 * USDC);

        address[] memory people = new address[](3);
        people[0] = ravi;
        people[1] = raj;
        people[2] = sita;
        uint256[] memory limits = new uint256[](3);
        limits[0] = 50 * USDC; // weekly limit 50 each
        limits[1] = 50 * USDC;
        limits[2] = 50 * USDC;

        vm.prank(owner);
        wallet.addPayees(people, limits);
    }

    function _sign(uint256 key, address payee, uint256 amount, bytes32 id) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, wallet.invoiceDigest(payee, amount, id));
        return abi.encodePacked(r, s, v);
    }

    function _pay(address payee, uint256 amount, bytes32 id, bytes memory sig) internal {
        vm.prank(agent);
        wallet.pay(payee, amount, id, sig);
    }

    // ---------- honest payments ----------

    function test_PaysRaviRajSita() public {
        _pay(ravi, 30 * USDC, "INV-001", _sign(raviKey, ravi, 30 * USDC, "INV-001"));
        _pay(raj, 20 * USDC, "INV-001", _sign(rajKey, raj, 20 * USDC, "INV-001")); // same ID, different person: fine
        _pay(sita, 40 * USDC, "S-77", _sign(sitaKey, sita, 40 * USDC, "S-77"));

        assertEq(usdc.balanceOf(ravi), 30 * USDC);
        assertEq(usdc.balanceOf(raj), 20 * USDC);
        assertEq(usdc.balanceOf(sita), 40 * USDC);
        assertEq(usdc.balanceOf(address(wallet)), 10_000 * USDC - 90 * USDC);
    }

    // ---------- attacks ----------

    function test_RejectsUnapprovedAddress() public {
        bytes memory sig = _sign(attackerKey, attacker, 10 * USDC, "X");
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.NotApproved.selector, attacker));
        _pay(attacker, 10 * USDC, "X", sig);
    }

    function test_RejectsSwappedPayee() public {
        // Ravi's invoice, but the agent tries to send it to Raj.
        bytes memory raviSig = _sign(raviKey, ravi, 30 * USDC, "INV-001");
        vm.expectRevert(AgentWallet.BadSignature.selector);
        _pay(raj, 30 * USDC, "INV-001", raviSig);
    }

    function test_RejectsChangedAmount() public {
        bytes memory sig = _sign(raviKey, ravi, 30 * USDC, "INV-001");
        vm.expectRevert(AgentWallet.BadSignature.selector);
        _pay(ravi, 45 * USDC, "INV-001", sig);
    }

    function test_RejectsFakeInvoiceClaimingToBeRavi() public {
        // Attacker signs an invoice "from Ravi" with their own key.
        bytes memory fakeSig = _sign(attackerKey, ravi, 30 * USDC, "INV-999");
        vm.expectRevert(AgentWallet.BadSignature.selector);
        _pay(ravi, 30 * USDC, "INV-999", fakeSig);
    }

    function test_RejectsDoublePayment() public {
        bytes memory sig = _sign(raviKey, ravi, 10 * USDC, "INV-001");
        _pay(ravi, 10 * USDC, "INV-001", sig);
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.AlreadyPaid.selector, ravi, bytes32("INV-001")));
        _pay(ravi, 10 * USDC, "INV-001", sig);
    }

    function test_RejectsRemovedPayee() public {
        vm.prank(owner);
        wallet.removePayee(ravi);
        bytes memory sig = _sign(raviKey, ravi, 10 * USDC, "INV-001");
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.NotApproved.selector, ravi));
        _pay(ravi, 10 * USDC, "INV-001", sig);
    }

    // ---------- limits ----------

    function test_DailyCapAcrossPayees() public {
        _pay(ravi, 50 * USDC, "A", _sign(raviKey, ravi, 50 * USDC, "A"));
        _pay(raj, 50 * USDC, "B", _sign(rajKey, raj, 50 * USDC, "B")); // total 100, at the cap

        bytes memory sig = _sign(sitaKey, sita, 10 * USDC, "C");
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.OverDailyCap.selector, 10 * USDC, 0));
        _pay(sita, 10 * USDC, "C", sig);

        // Next day the cap resets.
        vm.warp(block.timestamp + 1 days);
        _pay(sita, 10 * USDC, "C", sig);
        assertEq(usdc.balanceOf(sita), 10 * USDC);
    }

    function test_WeeklyLimitPerPayee() public {
        _pay(ravi, 30 * USDC, "A", _sign(raviKey, ravi, 30 * USDC, "A"));

        bytes memory sig = _sign(raviKey, ravi, 30 * USDC, "B");
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.OverWeeklyLimit.selector, ravi, 30 * USDC, 20 * USDC));
        _pay(ravi, 30 * USDC, "B", sig);

        // Next week it resets.
        vm.warp(block.timestamp + 1 weeks);
        _pay(ravi, 30 * USDC, "B", sig);
        assertEq(usdc.balanceOf(ravi), 60 * USDC);
    }

    // ---------- access control ----------

    function test_OnlyAgentCanPay() public {
        bytes memory sig = _sign(raviKey, ravi, 10 * USDC, "A");
        vm.prank(attacker);
        vm.expectRevert(AgentWallet.NotAgent.selector);
        wallet.pay(ravi, 10 * USDC, "A", sig);
    }

    function test_AgentCannotAddPayees() public {
        address[] memory people = new address[](1);
        people[0] = attacker;
        uint256[] memory limits = new uint256[](1);
        limits[0] = 1_000_000 * USDC;

        vm.prank(agent);
        vm.expectRevert(AgentWallet.NotOwner.selector);
        wallet.addPayees(people, limits);
    }

    function test_AgentCannotWithdraw() public {
        vm.prank(agent);
        vm.expectRevert(AgentWallet.NotOwner.selector);
        wallet.withdraw(agent, 1 * USDC);
    }

    // ---------- fuzz ----------

    /// Any amount over Ravi's weekly limit must fail; anything within it must succeed.
    function testFuzz_RaviLimitHolds(uint256 amount) public {
        amount = bound(amount, 1, 1_000 * USDC);
        bytes memory sig = _sign(raviKey, ravi, amount, "FUZZ");
        if (amount > 50 * USDC) vm.expectRevert();
        _pay(ravi, amount, "FUZZ", sig);
    }

    // ---------- scheduled payments ----------

    function _schedule(address payee, uint256 amount, bytes32 id, bytes memory sig) internal returns (uint256) {
        vm.prank(agent);
        return wallet.schedulePayment(payee, amount, id, sig, 0);
    }

    function test_ScheduledPaymentWaitsForDelay() public {
        uint256 due = block.timestamp + 1 hours;
        uint256 id = _schedule(ravi, 30 * USDC, "S-1", _sign(raviKey, ravi, 30 * USDC, "S-1"));

        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.TooEarly.selector, due));
        wallet.executeScheduled(id);

        vm.warp(due);
        vm.prank(agent);
        wallet.executeScheduled(id);
        assertEq(usdc.balanceOf(ravi), 30 * USDC);
    }

    function test_SchedulingReservesTheInvoice() public {
        bytes memory sig = _sign(raviKey, ravi, 30 * USDC, "S-1");
        _schedule(ravi, 30 * USDC, "S-1", sig);
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.AlreadyPaid.selector, ravi, bytes32("S-1")));
        _pay(ravi, 30 * USDC, "S-1", sig);
    }

    function test_OwnerCancelReleasesTheInvoice() public {
        bytes memory sig = _sign(raviKey, ravi, 30 * USDC, "S-1");
        uint256 id = _schedule(ravi, 30 * USDC, "S-1", sig);

        vm.prank(owner);
        wallet.cancelScheduled(id);

        vm.warp(block.timestamp + 1 hours);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.NotPending.selector, id));
        wallet.executeScheduled(id);

        _pay(ravi, 30 * USDC, "S-1", sig); // released, so it can be paid normally
        assertEq(usdc.balanceOf(ravi), 30 * USDC);
    }

    function test_AgentCanCancelItsOwnScheduledPayment() public {
        uint256 id = _schedule(ravi, 30 * USDC, "S-1", _sign(raviKey, ravi, 30 * USDC, "S-1"));
        vm.prank(agent);
        wallet.cancelScheduled(id);
        (,,,, AgentWallet.Status status) = wallet.scheduled(id);
        assertEq(uint256(status), uint256(AgentWallet.Status.Cancelled));
    }

    function test_ScheduledPaymentsStillHitLimits() public {
        uint256 a = _schedule(ravi, 30 * USDC, "S-1", _sign(raviKey, ravi, 30 * USDC, "S-1"));
        uint256 b = _schedule(ravi, 30 * USDC, "S-2", _sign(raviKey, ravi, 30 * USDC, "S-2"));
        vm.warp(block.timestamp + 1 hours);

        vm.startPrank(agent);
        wallet.executeScheduled(a);
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.OverWeeklyLimit.selector, ravi, 30 * USDC, 20 * USDC));
        wallet.executeScheduled(b);
        vm.stopPrank();
    }

    function test_ScheduledPaymentFailsIfPayeeRemoved() public {
        uint256 id = _schedule(ravi, 30 * USDC, "S-1", _sign(raviKey, ravi, 30 * USDC, "S-1"));
        vm.prank(owner);
        wallet.removePayee(ravi);
        vm.warp(block.timestamp + 1 hours);

        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.NotApproved.selector, ravi));
        wallet.executeScheduled(id);
    }

    function test_CannotScheduleToUnapprovedAddress() public {
        bytes memory sig = _sign(attackerKey, attacker, 10 * USDC, "X");
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.NotApproved.selector, attacker));
        wallet.schedulePayment(attacker, 10 * USDC, "X", sig, 0);
    }

    function test_StrangerCannotExecuteOrCancel() public {
        uint256 id = _schedule(ravi, 30 * USDC, "S-1", _sign(raviKey, ravi, 30 * USDC, "S-1"));
        vm.warp(block.timestamp + 1 hours);

        vm.startPrank(attacker);
        vm.expectRevert(AgentWallet.NotOwnerOrAgent.selector);
        wallet.executeScheduled(id);
        vm.expectRevert(AgentWallet.NotOwnerOrAgent.selector);
        wallet.cancelScheduled(id);
        vm.stopPrank();
    }

    // ---------- payee proposals ----------

    function test_ProposedPayeeCannotBePaidUntilOwnerApproves() public {
        vm.prank(agent);
        wallet.proposePayee(attacker, "New Design Studio", "Says it handles Ravi's invoices now");
        assertTrue(wallet.proposed(attacker));

        bytes memory sig = _sign(attackerKey, attacker, 10 * USDC, "X");
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.NotApproved.selector, attacker));
        _pay(attacker, 10 * USDC, "X", sig);

        vm.prank(owner);
        wallet.approveProposal(attacker, 20 * USDC);
        _pay(attacker, 10 * USDC, "X", sig);
        assertEq(usdc.balanceOf(attacker), 10 * USDC);
    }

    function test_AgentCannotApproveItsOwnProposal() public {
        vm.startPrank(agent);
        wallet.proposePayee(attacker, "Attacker", "");
        vm.expectRevert(AgentWallet.NotOwner.selector);
        wallet.approveProposal(attacker, 1_000 * USDC);
        vm.stopPrank();
    }

    function test_RejectedProposalCannotBeApprovedLater() public {
        vm.prank(agent);
        wallet.proposePayee(attacker, "Attacker", "");
        vm.startPrank(owner);
        wallet.rejectProposal(attacker);
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.NotProposed.selector, attacker));
        wallet.approveProposal(attacker, 20 * USDC);
        vm.stopPrank();
    }

    function test_CannotProposeSomeoneAlreadyApproved() public {
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.AlreadyApproved.selector, ravi));
        wallet.proposePayee(ravi, "Ravi", "");
    }

    // ---------- recurring payments ----------

    function _proposeRecurring(address payee, uint256 amount, uint256 interval) internal returns (uint256) {
        vm.prank(agent);
        return wallet.proposeRecurring(payee, amount, interval);
    }

    function test_RecurringNeedsOwnerApprovalThenRunsOnSchedule() public {
        uint256 id = _proposeRecurring(raj, 20 * USDC, 30 days);

        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.RecurringNotApproved.selector, id));
        wallet.runRecurring(id);

        vm.prank(owner);
        wallet.approveRecurring(id);

        vm.startPrank(agent);
        wallet.runRecurring(id);
        assertEq(usdc.balanceOf(raj), 20 * USDC);

        vm.expectRevert(abi.encodeWithSelector(AgentWallet.TooEarly.selector, block.timestamp + 30 days));
        wallet.runRecurring(id);

        vm.warp(block.timestamp + 30 days);
        wallet.runRecurring(id);
        assertEq(usdc.balanceOf(raj), 40 * USDC);
        vm.stopPrank();
    }

    function test_RecurringToUnapprovedAddressFails() public {
        uint256 id = _proposeRecurring(attacker, 20 * USDC, 30 days);
        vm.prank(owner);
        wallet.approveRecurring(id); // even a careless owner can't make this pay
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.NotApproved.selector, attacker));
        wallet.runRecurring(id);
    }

    function test_RecurringStillHitsLimits() public {
        uint256 id = _proposeRecurring(raj, 60 * USDC, 7 days);
        vm.prank(owner);
        wallet.approveRecurring(id);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.OverWeeklyLimit.selector, raj, 60 * USDC, 50 * USDC));
        wallet.runRecurring(id);
    }

    function test_CancelledRecurringStops() public {
        uint256 id = _proposeRecurring(raj, 20 * USDC, 30 days);
        vm.prank(owner);
        wallet.approveRecurring(id);
        vm.startPrank(agent);
        wallet.cancelRecurring(id);
        vm.expectRevert(abi.encodeWithSelector(AgentWallet.RecurringInactive.selector, id));
        wallet.runRecurring(id);
        vm.stopPrank();
    }

    function test_RecurringIntervalMustBeAtLeastADay() public {
        vm.prank(agent);
        vm.expectRevert(AgentWallet.BadInterval.selector);
        wallet.proposeRecurring(raj, 20 * USDC, 1 hours);
    }
}
