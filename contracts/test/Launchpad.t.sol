// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/Launchpad.sol";

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function transfer(address to, uint256 a) external returns (bool) {
        require(balanceOf[msg.sender] >= a); balanceOf[msg.sender] -= a; balanceOf[to] += a; return true;
    }
    function transferFrom(address f, address t, uint256 a) external returns (bool) {
        require(balanceOf[f] >= a && allowance[f][msg.sender] >= a);
        allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[t] += a; return true;
    }
}

contract LaunchpadTest is Test {
    Launchpad lp;
    MockToken tok;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    // price=0.001 ETH/token, hardCap=10 ETH, softCap=5 ETH, max=2 ETH
    // whitelist 1 day, public 1 day, vesting 7 days
    uint256 PRICE = 0.001 ether;

    function setUp() public {
        tok = new MockToken();
        lp = new Launchpad(address(tok), PRICE, 10 ether, 5 ether, 2 ether, 1 days, 1 days, 7 days);
        tok.mint(address(lp), 100_000e18);
        vm.deal(alice, 50 ether);
        vm.deal(bob, 50 ether);
        address[] memory wl = new address[](1);
        wl[0] = alice;
        lp.addWhitelist(wl);
    }

    // ─── Constructor ─────────────────────────────────────────────────
    function test_constructor() public view {
        assertEq(lp.price(), PRICE);
        assertEq(lp.hardCap(), 10 ether);
        assertEq(lp.softCap(), 5 ether);
    }

    function test_constructor_zeroToken() public {
        vm.expectRevert(bytes("zero token"));
        new Launchpad(address(0), PRICE, 10 ether, 5 ether, 2 ether, 1 days, 1 days, 0);
    }

    function test_constructor_invalidCaps() public {
        vm.expectRevert(bytes("invalid caps"));
        new Launchpad(address(tok), PRICE, 5 ether, 10 ether, 2 ether, 1 days, 1 days, 0);
    }

    // ─── Phase ───────────────────────────────────────────────────────
    function test_phase_none() public view {
        assertEq(uint256(lp.phase()), uint256(Launchpad.Phase.None));
    }

    function test_phase_whitelist() public {
        lp.start();
        assertEq(uint256(lp.phase()), uint256(Launchpad.Phase.Whitelist));
    }

    function test_phase_public() public {
        lp.start();
        vm.warp(block.timestamp + 1 days);
        assertEq(uint256(lp.phase()), uint256(Launchpad.Phase.Public));
    }

    function test_phase_ended() public {
        lp.start();
        vm.warp(block.timestamp + 2 days);
        assertEq(uint256(lp.phase()), uint256(Launchpad.Phase.Ended));
    }

    // ─── Start ───────────────────────────────────────────────────────
    function test_start() public {
        lp.start();
        assertTrue(lp.startTime() > 0);
    }

    function test_start_already() public {
        lp.start();
        vm.expectRevert(bytes("already started"));
        lp.start();
    }

    // ─── Contribute ──────────────────────────────────────────────────
    function test_contribute_whitelist() public {
        lp.start();
        vm.prank(alice);
        lp.contribute{value: 1 ether}();
        assertEq(lp.contributions(alice), 1 ether);
        assertEq(lp.totalRaised(), 1 ether);
    }

    function test_contribute_public() public {
        lp.start();
        vm.warp(block.timestamp + 1 days);
        vm.prank(bob);
        lp.contribute{value: 1 ether}();
        assertEq(lp.contributions(bob), 1 ether);
    }

    function test_contribute_notWhitelisted() public {
        lp.start();
        vm.prank(bob);
        vm.expectRevert(bytes("not whitelisted"));
        lp.contribute{value: 1 ether}();
    }

    function test_contribute_notActive() public {
        vm.prank(alice);
        vm.expectRevert(bytes("not active"));
        lp.contribute{value: 1 ether}();
    }

    function test_contribute_exceedsMax() public {
        lp.start();
        vm.startPrank(alice);
        lp.contribute{value: 2 ether}();
        vm.expectRevert(bytes("exceeds max"));
        lp.contribute{value: 1 ether}();
        vm.stopPrank();
    }

    function test_contribute_exceedsCap() public {
        lp.start();
        vm.warp(block.timestamp + 1 days); // public
        for (uint256 i; i < 5; i++) {
            address user = address(uint160(100 + i));
            vm.deal(user, 3 ether);
            vm.prank(user);
            lp.contribute{value: 2 ether}();
        }
        // 10 ETH raised = hardCap
        address extra = address(uint160(200));
        vm.deal(extra, 3 ether);
        vm.prank(extra);
        vm.expectRevert(bytes("exceeds cap"));
        lp.contribute{value: 1 ether}();
    }

    function test_contribute_zero() public {
        lp.start();
        vm.prank(alice);
        vm.expectRevert(bytes("zero value"));
        lp.contribute();
    }

    // ─── Finalize ────────────────────────────────────────────────────
    function test_finalize_success() public {
        lp.start();
        vm.warp(block.timestamp + 1 days);
        // Raise 6 ETH (above softCap)
        for (uint256 i; i < 3; i++) {
            address user = address(uint160(100 + i));
            vm.deal(user, 3 ether);
            vm.prank(user);
            lp.contribute{value: 2 ether}();
        }
        vm.warp(block.timestamp + 1 days);
        uint256 ownerBal = address(this).balance;
        lp.finalize();
        assertTrue(lp.finalized());
        assertEq(address(this).balance, ownerBal + 6 ether);
    }

    function test_finalize_failed() public {
        lp.start();
        vm.warp(block.timestamp + 1 days);
        vm.prank(bob);
        lp.contribute{value: 2 ether}();
        vm.warp(block.timestamp + 1 days);
        lp.finalize();
        assertEq(uint256(lp.phase()), uint256(Launchpad.Phase.Failed));
    }

    function test_finalize_notEnded() public {
        lp.start();
        vm.expectRevert(bytes("not ended"));
        lp.finalize();
    }

    function test_finalize_already() public {
        lp.start();
        vm.warp(block.timestamp + 2 days);
        lp.finalize();
        vm.expectRevert(bytes("already finalized"));
        lp.finalize();
    }

    // ─── Refund ──────────────────────────────────────────────────────
    function test_refund() public {
        lp.start();
        vm.warp(block.timestamp + 1 days);
        vm.prank(bob);
        lp.contribute{value: 2 ether}();
        vm.warp(block.timestamp + 1 days);
        lp.finalize(); // failed (2 < 5 softCap)

        uint256 bobBal = bob.balance;
        vm.prank(bob);
        lp.refund();
        assertEq(bob.balance, bobBal + 2 ether);
    }

    function test_refund_notRefundable() public {
        vm.prank(bob);
        vm.expectRevert(bytes("not refundable"));
        lp.refund();
    }

    // ─── Claim + Vesting ─────────────────────────────────────────────
    function test_claim_fullVested() public {
        lp.start();
        vm.warp(block.timestamp + 1 days);
        vm.prank(bob);
        lp.contribute{value: 1 ether}();
        // Meet softCap
        for (uint256 i; i < 3; i++) {
            address u = address(uint160(400 + i));
            vm.deal(u, 3 ether);
            vm.prank(u);
            lp.contribute{value: 2 ether}();
        }
        vm.warp(block.timestamp + 1 days);
        lp.finalize();
        // Wait full vesting
        vm.warp(block.timestamp + 7 days);
        uint256 expected = (1 ether * 1e18) / PRICE;
        vm.prank(bob);
        lp.claim();
        assertEq(tok.balanceOf(bob), expected);
    }

    function test_claim_partialVested() public {
        lp.start();
        vm.warp(block.timestamp + 1 days);
        vm.prank(bob);
        lp.contribute{value: 1 ether}();

        // Fill softCap
        for (uint256 i; i < 3; i++) {
            address u = address(uint160(300 + i));
            vm.deal(u, 3 ether);
            vm.prank(u);
            lp.contribute{value: 2 ether}();
        }

        vm.warp(block.timestamp + 1 days);
        lp.finalize();
        // Half vesting (3.5 days)
        vm.warp(block.timestamp + 3.5 days);
        vm.prank(bob);
        lp.claim();
        uint256 fullAmount = (1 ether * 1e18) / PRICE;
        // Should be ~50%
        assertTrue(tok.balanceOf(bob) > fullAmount / 3);
        assertTrue(tok.balanceOf(bob) < fullAmount);
    }

    function test_claim_notFinalized() public {
        vm.prank(bob);
        vm.expectRevert(bytes("not finalized"));
        lp.claim();
    }

    // ─── Admin ───────────────────────────────────────────────────────
    function test_whitelist() public view {
        assertTrue(lp.whitelisted(alice));
        assertFalse(lp.whitelisted(bob));
    }

    function test_removeWhitelist() public {
        address[] memory wl = new address[](1);
        wl[0] = alice;
        lp.removeWhitelist(wl);
        assertFalse(lp.whitelisted(alice));
    }

    function test_timeLeft() public {
        lp.start();
        assertEq(lp.timeLeft(), 2 days);
        vm.warp(block.timestamp + 2 days);
        assertEq(lp.timeLeft(), 0);
    }

    receive() external payable {}
}
