// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/ObsCorralFarmDAO.sol";

contract ObsCorralFarmDAOTest is Test {
    ObsCorralFarmDAO dao;
    address admin = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    address user = address(0x123);

    function setUp() public {
        dao = new ObsCorralFarmDAO();
    }

    function testInitialState() public {
        assertTrue(dao.spendingAuthorizedByRobot());
        assertEq(dao.ADMIN_CONTROLLER(), admin);
        assertEq(dao.OBS_TOKEN(), 0x2D8760e2877148d239a54952A458710553B2B54b);
    }

    function testRobotHardwareSetupAndImmutability() public {
        bytes memory mockPqcKey = hex"deadbeef";

        // Impersonate authorized admin controller
        vm.prank(admin);
        dao.setupRoomieRobotAndLock(mockPqcKey);
        assertTrue(dao.robotInitialized());

        // Test revocation to permanent immutability
        vm.prank(admin);
        dao.revokeAndUpdateToImmutable();
        assertTrue(dao.immutabilityRevoked());

        // Verify updates are blocked after immutability is locked
        vm.prank(admin);
        vm.expectRevert("DAO: Contract is permanently immutable");
        dao.setupRoomieRobotAndLock(hex"11223344");
    }

    function testProposalThresholdRevertWithoutLp() public {
        vm.prank(user);
        vm.expectRevert("DAO: Requires 50 monthly LP tokens to propose");
        dao.createProposal("Off-grid Solar Array Expansion");
    }

    function testRobotAuthorizationTimelock() public {
        bytes memory mockPqcKey = hex"cafebabecafe";
        vm.prank(admin);
        dao.setupRoomieRobotAndLock(mockPqcKey);

        // Try refreshing authorization before 2 months elapse
        vm.prank(user);
        vm.expectRevert("DAO: 2-month timeout not reached");
        dao.refreshRobotAuthorization(hex"12345678");

        // Fast forward 60 days
        warpTime(60 days);

        // Successful authorization refresh with valid even-nibble hex bytes
        dao.refreshRobotAuthorization(hex"12345678");
        assertTrue(dao.spendingAuthorizedByRobot());
    }

    function warpTime(uint256 duration) internal {
        vm.warp(block.timestamp + duration);
    }
}
