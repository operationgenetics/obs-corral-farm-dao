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

    function testOffGridAndHQConstants() public view {
        assertEq(dao.HQ_LOCATION(), "Tucson, Arizona (Largest Coral Facility on Earth)");
        assertEq(dao.OFF_GRID_SYSTEMS(), "100% Off-grid infrastructure powered by heavy-duty Solar arrays, industrial Battery Storage, and Atmospheric Water Generation (AWG).");
    }

    function testDeploymentAndRobotSetup() public {
        bytes32 mockPublicKeyHash = keccak256(abi.encodePacked("roomie_bot_pqc_biometric_key"));
        vm.prank(robotWallet);
        dao.setupRoomieRobotAndLock(mockPublicKeyHash);
        assertEq(dao.robotHybridPublicKeyHash(), mockPublicKeyHash);
        vm.prank(robotWallet);
        dao.revokeAndUpdatePermission();
        assertTrue(dao.isImmutable());
    }

    function testMembershipAndScubaVerification() public {
        vm.prank(user1);
        dao.registerMembership(true);
        assertTrue(dao.isMember(user1));
        assertTrue(dao.isScubaCertified(user1));
        assertEq(dao.memberCount(), 1);
        vm.prank(user1);
        dao.burnMembershipToExit();
        assertFalse(dao.isMember(user1));
        assertEq(dao.memberCount(), 0);
    }

    function testMonthlyLPAndTripProposals() public {
        uint256 currentMonth = 202608;
        vm.prank(user1);
        dao.registerMembership(true);
        
        dao.issueMonthlyLP(user1, currentMonth);
        
        vm.prank(user1);
        dao.createOceanTripProposal("Florida Keys Reef", 450, currentMonth);
        
        vm.prank(user1);
        dao.vote(1, true, currentMonth);
        
        // Exactly 8 components matching Proposal struct (id, proposer, location, peopleCount, votesFor, votesAgainst, deadline, executed)
        (,,,, uint256 updatedVotesFor,,,) = dao.proposals(1);
        assertEq(updatedVotesFor, 100 * 1e18);
    }

    function testRobotAuthorizationTimeout() public {
        vm.prank(robotWallet);
        vm.expectRevert("Must wait 2 months");
        dao.robotAuthorizeProjectFunds();
        skip(60 days);
        vm.prank(robotWallet);
        dao.robotAuthorizeProjectFunds();
    }
}
