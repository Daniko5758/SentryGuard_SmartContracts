// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/SentryGate.sol";

contract SentryGateTest is Test {
    SentryGate gate;

    address owner = address(this);
    address alice = address(0xA11CE);
    address bob   = address(0xB0B);
    address feeRecipient = address(0xFEE);

    uint256 subPrice = 0.0001 ether;
    uint32  subPeriod = 30 days;
    uint256 packPrice = 0.00005 ether;
    uint32  packAmount = 5;

    function setUp() public {
        gate = new SentryGate(
            feeRecipient,
            subPrice,
            subPeriod,
            packPrice,
            packAmount,
            address(0), // ETH-only
            0,
            0
        );

        vm.deal(alice, 10 ether);
        vm.deal(bob, 10 ether);
    }

    function testCannotAddDocumentWithoutSubscriptionOrCredits() public {
        vm.prank(alice);
        vm.expectRevert(SentryGate.NotAuthorizedToUpload.selector);
        gate.addDocument("cid", bytes32("hash"), "name");
    }
    
    function testRevokeAndUnrevokeDocument() public {
        // aktifkan akses upload dulu (subscription atau credits)
        vm.prank(alice);
        gate.paySubscriptionETH{value: subPrice}(1);

        vm.prank(alice);
        gate.addDocument("cid1", bytes32("h1"), "n1");

        // revoke
        vm.prank(alice);
        gate.revokeDocument(0);
        assertTrue(gate.isRevoked(alice, 0));

        // unrevoke
        vm.prank(alice);
        gate.unrevokeDocument(0);
        assertFalse(gate.isRevoked(alice, 0));
    }

    function testCannotRevokeInvalidIndex() public {
        vm.prank(alice);
        gate.paySubscriptionETH{value: subPrice}(1);

        vm.prank(alice);
        vm.expectRevert(bytes("INVALID_INDEX"));
        gate.revokeDocument(0);
    }

    function testCannotUnrevokeInvalidIndex() public {
        vm.prank(alice);
        vm.expectRevert(bytes("INVALID_INDEX"));
        gate.unrevokeDocument(0);
    }

    function testSubscriptionEnablesUpload() public {
        vm.prank(alice);
        gate.paySubscriptionETH{value: subPrice}(1);

        (bool canUpload, bool subActive,, uint32 credits) = gate.accessStatus(alice);
        assertTrue(canUpload);
        assertTrue(subActive);
        assertEq(credits, 0);

        vm.prank(alice);
        gate.addDocument("bafy123", bytes32("hash"), "encName");

        assertEq(gate.getDocumentCount(alice), 1);
    }

    function testCreditsEnableUploadAndDecrementWhenNoSubscription() public {
        vm.prank(alice);
        gate.buyCreditsETH{value: packPrice}(1); // 1 pack => 5 credits

        (bool canUpload, bool subActive,, uint32 credits) = gate.accessStatus(alice);
        assertTrue(canUpload);
        assertFalse(subActive);
        assertEq(credits, 5);

        vm.prank(alice);
        gate.addDocument("cid1", bytes32("h1"), "n1");
        (, , , credits) = gate.accessStatus(alice);
        assertEq(credits, 4);

        vm.prank(alice);
        gate.addDocument("cid2", bytes32("h2"), "n2");
        (, , , credits) = gate.accessStatus(alice);
        assertEq(credits, 3);

        assertEq(gate.getDocumentCount(alice), 2);
    }

    function testCreditsNotDecrementedIfSubscriptionActive() public {
        vm.prank(alice);
        gate.buyCreditsETH{value: packPrice}(1); // credits=5

        vm.prank(alice);
        gate.paySubscriptionETH{value: subPrice}(1); // activate subscription

        vm.prank(alice);
        gate.addDocument("cid", bytes32("h"), "n");

        (, bool subActive,, uint32 credits) = gate.accessStatus(alice);
        assertTrue(subActive);
        assertEq(credits, 5); // should not decrement
    }

    function testSubscriptionExtendsFromMaxNowOrExpiry() public {
        vm.prank(alice);
        gate.paySubscriptionETH{value: subPrice}(1);

        (, , uint256 expiry1,) = gate.accessStatus(alice);

        // pay again immediately -> should extend
        vm.prank(alice);
        gate.paySubscriptionETH{value: subPrice}(1);

        (, , uint256 expiry2,) = gate.accessStatus(alice);
        assertGt(expiry2, expiry1);
        assertEq(expiry2 - expiry1, subPeriod);
    }

    function testSubscriptionExpiresThenCreditsStillWork() public {
        // buy credits
        vm.prank(alice);
        gate.buyCreditsETH{value: packPrice}(1); // 5 credits

        // buy subscription
        vm.prank(alice);
        gate.paySubscriptionETH{value: subPrice}(1);

        // warp beyond expiry
        vm.warp(block.timestamp + subPeriod + 1);

        // now subscription inactive, but credits exist => should still upload and decrement
        vm.prank(alice);
        gate.addDocument("cid", bytes32("h"), "n");

        (, bool subActive,, uint32 credits) = gate.accessStatus(alice);
        assertFalse(subActive);
        assertEq(credits, 4);
    }

    function testAdminCanUpdatePlans() public {
        gate.setSubscriptionPlan(0.002 ether, 0, 7 days);
        gate.setCreditPack(0.001 ether, 0, 10);
        assertEq(gate.subscriptionPriceWei(), 0.002 ether);
        assertEq(gate.subscriptionPeriod(), 7 days);
        assertEq(gate.creditPackPriceWei(), 0.001 ether);
        assertEq(gate.creditPackAmount(), 10);
    }

    function testNonOwnerCannotUpdatePlans() public {
        vm.prank(alice);
        vm.expectRevert(); // Ownable revert
        gate.setSubscriptionPlan(1, 0, 1);

        vm.prank(alice);
        vm.expectRevert();
        gate.setCreditPack(1, 0, 1);
    }

    function testEmptyCidReverts() public {
        vm.prank(alice);
        gate.paySubscriptionETH{value: subPrice}(1);

        vm.prank(alice);
        vm.expectRevert(SentryGate.EmptyCID.selector);
        gate.addDocument("", bytes32("h"), "n");
    }

    function testFeeRecipientReceivesETHOnPayment() public {
    uint256 before = feeRecipient.balance;

    vm.prank(alice);
    gate.paySubscriptionETH{value: subPrice}(1);

    uint256 afterBal = feeRecipient.balance;
    assertEq(afterBal - before, subPrice);
    }

    function testWithdrawETHDoesNothingWhenForwarding() public {
        vm.prank(alice);
        gate.paySubscriptionETH{value: subPrice}(1);

        uint256 before = feeRecipient.balance;
        gate.withdrawETH(); // contract balance should be 0
        uint256 afterBal = feeRecipient.balance;

        assertEq(afterBal, before);
    }

}
