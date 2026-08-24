// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Script.sol";
import "../src/CoralFarmDAO.sol";

contract DeployCoralFarm is Script {
    function run() external {
        vm.startBroadcast();
        CoralFarmDAO dao = new CoralFarmDAO();
        vm.stopBroadcast();
    }
}
