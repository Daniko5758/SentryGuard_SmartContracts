// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Script.sol";
import {SentryGate} from "../src/SentryGate.sol";

contract DeployVault is Script {
    function run() external returns (SentryGate gate) {
        uint256 pk = vm.envUint("PRIVATE_KEY");

        address feeRecipient = vm.envAddress("FEE_RECIPIENT");

        uint256 subPriceWei = vm.envUint("SUB_PRICE_WEI");
        uint32  subPeriod   = uint32(vm.envUint("SUB_PERIOD_SECONDS"));

        uint256 packPriceWei = vm.envUint("PACK_PRICE_WEI");
        uint32  packAmount   = uint32(vm.envUint("PACK_AMOUNT"));

        // Optional token mode
        address paymentToken = vm.envOr("PAYMENT_TOKEN", address(0));
        uint256 subPriceToken = vm.envOr("SUB_PRICE_TOKEN", uint256(0));
        uint256 packPriceToken = vm.envOr("PACK_PRICE_TOKEN", uint256(0));

        vm.startBroadcast(pk);
        gate = new SentryGate(
            feeRecipient,
            subPriceWei,
            subPeriod,
            packPriceWei,
            packAmount,
            paymentToken,
            subPriceToken,
            packPriceToken
        );
        vm.stopBroadcast();
    }
}
