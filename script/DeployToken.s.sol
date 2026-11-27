// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Script, console } from "forge-std/Script.sol";
import { MockUSDC } from "../src/MockUSDC.sol";

/// @notice Step 1 (Base Sepolia): deploy the demo token.
///         The reactive contract subscribes to this token's Approval events, so it goes first.
contract DeployToken is Script {
    function run() external returns (MockUSDC token) {
        vm.startBroadcast();
        token = new MockUSDC();
        vm.stopBroadcast();
        console.log("MockUSDC:", address(token));
    }
}
