// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Script.sol";
import "../src/SentryGate.sol";
import "../src/MockIDRX.sol";

contract DeployVault is Script {
    function run() external {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address feeReceiver = vm.addr(deployerKey); 

        vm.startBroadcast(deployerKey);

        // 1. Deploy Mock Token
        MockIDRX token = new MockIDRX();
        console.log("MockIDRX Address:", address(token));

        SentryGate gate = new SentryGate(
            address(token),
            feeReceiver
        );
        console.log("SentryGate Address:", address(gate));

        vm.stopBroadcast();
    }
}