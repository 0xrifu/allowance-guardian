// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Script, console } from "forge-std/Script.sol";
import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { MockUSDC } from "../src/MockUSDC.sol";
import { GuardianVault } from "../src/GuardianVault.sol";

/// @notice Reserve-crediting entry point exposed by the system contract and callback proxies.
interface IReserves {
    function depositTo(address contract_) external payable;
}

/// @notice Step 3 (Base Sepolia): deploy the vault, fund it, and credit its callback reserves.
/// @dev Env: TOKEN, GUARDIAN (Lasna reactive contract), VAULT_FUNDING_WEI (ETH held by the vault),
///      RESERVE_WEI (ETH credited through the callback proxy so callbacks can be billed).
contract DeployVault is Script {
    uint256 internal constant SAFE_LIMIT = 100e6;
    address internal constant CALLBACK_PROXY = 0x476F44b11F5C942c58f4c8E3d0300E5710743585;

    function run() external returns (GuardianVault vault) {
        address token = vm.envAddress("TOKEN");
        address guardian = vm.envAddress("GUARDIAN");
        uint256 vaultFunding = vm.envUint("VAULT_FUNDING_WEI");
        uint256 reserve = vm.envUint("RESERVE_WEI");

        vm.startBroadcast();
        vault = new GuardianVault{ value: vaultFunding }(
            IPayable(payable(CALLBACK_PROXY)), guardian, token, SAFE_LIMIT
        );

        MockUSDC(token).mint(msg.sender, 1_000_000e6);
        MockUSDC(token).approve(address(vault), 1_000_000e6);
        vault.deposit(1_000_000e6);

        IReserves(CALLBACK_PROXY).depositTo{ value: reserve }(address(vault));
        vm.stopBroadcast();
        console.log("GuardianVault:", address(vault));
    }
}
