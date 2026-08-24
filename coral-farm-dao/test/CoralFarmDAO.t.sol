// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/CoralFarmDAO.sol";

contract CoralFarmDAOTest is Test {
    CoralFarmDAO dao;
    address user1 = address(0x1);
    address robotWallet = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;

    function setUp() public {
        dao = new CoralFarmDAO();
    }

    function testDeploymentAndRobotSetup() public {
        bytes32 mockPublicKeyHash = keccak256(abi.encodePacked("mock_pqc_biometric_key"));
        
        vm.prank(robotWallet);
        dao.setupRoomieRobotAndLock(mockPublicKeyHash);
        
        assertEq(dao.robotHybridPublicKeyHash(), mockPublicKeyHash);

        vm.prank(robotWallet);
        dao.revokeAndUpdatePermission();
        assertTrue(dao.isImmutable());
    }

    function testMembershipAndBurn() public {
        vm.prank(user1);
        dao.registerMembership(true);
        assertTrue(dao.isMember(user1));

        vm.prank(user1);
        dao.burnMembershipToExit();
        assertFalse(dao.isMember(user1));
    }

    function testRobotAuthorizationTimeout() public {
        vm.prank(robotWallet);
        vm.expectRevert("Must wait 2 months between authorizations");
        dao.robotAuthorizeProjectFunds();

        skip(60 days);

        vm.prank(robotWallet);
        dao.robotAuthorizeProjectFunds();
    }
}
