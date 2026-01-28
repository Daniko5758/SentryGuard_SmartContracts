// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/SentryGate.sol";
import "../src/MockIDRX.sol";

// Interface untuk menangkap Error bawaan OpenZeppelin
interface IERC20Errors {
    error ERC20InsufficientAllowance(address spender, uint256 allowance, uint256 needed);
}

contract SentryGateTest is Test {
    SentryGate public gate;
    MockIDRX public token;

    address public owner = address(this);
    address public alice = address(0xA11CE); 
    address public bob = address(0xB0B);     
    address public feeRecipient = address(0x99);

    // Variabel pembantu untuk 6 Desimal
    uint256 constant DECIMALS = 10**6; 

    function setUp() public {
        // 1. Deploy
        token = new MockIDRX();
        gate = new SentryGate(address(token), feeRecipient);

        // 2. Setup Saldo Alice (1 Juta IDRX)
        // Kita pakai DECIMALS (6)
        token.mint(alice, 1_000_000 * DECIMALS);
        
        // 3. Alice Approve SentryGate
        vm.prank(alice);
        token.approve(address(gate), 1_000_000 * DECIMALS);
    }

    // --- TEST 1: Langganan (Happy Path) ---
    function testSubscriptionFlow() public {
        vm.startPrank(alice);
        
        // Bayar 50.000 IDRX
        gate.paySubscription();
        
        // Upload
        gate.addDocument("QmCid123", "Hash123", "EncName123");
        
        // Cek Storage
        SentryGate.Document[] memory docs = gate.getMyDocs();
        assertEq(docs.length, 1);
        assertEq(docs[0].cid, "QmCid123");

        vm.stopPrank();
    }

    // --- TEST 2: Kredit Eceran (Happy Path) ---
    function testCreditFlow() public {
        vm.startPrank(alice);
        
        // Beli Kredit (10.000 IDRX)
        gate.buyCredits();
        
        (, , uint256 credits) = gate.verifyPayment(alice);
        assertEq(credits, 5, "Harusnya dapat 5 kredit");

        // Pakai 1 kredit
        gate.addDocument("QmCidA", "HashA", "EncNameA");
        
        (, , credits) = gate.verifyPayment(alice);
        assertEq(credits, 4, "Harusnya sisa 4 kredit");

        vm.stopPrank();
    }

    // --- TEST 3: Revert PaymentRequired ---
    function testRevertAccessDenied() public {
        vm.startPrank(bob);
        
        // Bob tidak punya saldo & tidak bayar
        // Harapannya: Kena tendang logic x402
        vm.expectRevert(SentryGate.PaymentRequired.selector);
        
        gate.addDocument("QmMaling", "HashMaling", "EncNameMaling");
        vm.stopPrank();
    }

    // --- TEST 4: Revert ERC20 Insufficient Allowance ---
    function testRevertPaymentWithoutAllowance() public {
        vm.startPrank(bob);
        
        // Bob punya saldo, TAPI lupa Approve
        token.mint(bob, 100_000 * DECIMALS);
        
        // Harapannya: Kena error dari Token (bukan dari SentryGate)
        vm.expectRevert(
            abi.encodeWithSelector(
                IERC20Errors.ERC20InsufficientAllowance.selector,
                address(gate),       // Spender
                0,                   // Allowance saat ini
                50_000 * DECIMALS    // Yang dibutuhkan (50k)
            )
        );

        gate.paySubscription();
        vm.stopPrank();
    }

    // --- TEST 5: Revert InvalidCID ---
    function testRevertEmptyCID() public {
        vm.startPrank(alice);
        gate.paySubscription(); 

        // Input CID kosong
        vm.expectRevert(SentryGate.InvalidCID.selector);

        gate.addDocument("", "Hash", "Name");
        vm.stopPrank();
    }
    
    // --- TEST 6: Cek Uang Masuk (Treasury) ---
    function testFeeTransfer() public {
        uint256 awal = token.balanceOf(feeRecipient);
        
        vm.prank(alice);
        gate.paySubscription(); // 50.000 IDRX
        
        uint256 akhir = token.balanceOf(feeRecipient);
        
        // Pastikan nambah 50.000 (dengan 6 desimal)
        assertEq(akhir - awal, 50_000 * DECIMALS);
    }
}