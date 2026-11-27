// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Script, console } from "forge-std/Script.sol";
import { AllowanceGuardian } from "../src/AllowanceGuardian.sol";

/// @notice Step 2 (Reactive Lasna): deploy the reactive contract, funded with lREACT.
/// @dev Env: TOKEN (Base Sepolia MockUSDC), FUNDING_WEI (lREACT sent at deployment).
///      The contract pays for its own reactive transactions, so funding is not optional.
contract DeployGuardian is Script {
    uint256 internal constant SAFE_LIMIT = 100e6;

    function run() external returns (AllowanceGuardian guardian) {
        address token = vm.envAddress("TOKEN");
        uint256 funding = vm.envUint("FUNDING_WEI");

        vm.startBroadcast();
        guardian = new AllowanceGuardian{ value: funding }(token, SAFE_LIMIT);
        vm.stopBroadcast();
        console.log("AllowanceGuardian:", address(guardian));
    }
}
