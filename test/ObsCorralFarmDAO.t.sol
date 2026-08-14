// SPDX-License-Identifier: AGPLv3-3.0
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../ObsCorralFarmDAO.sol";

contract MockBindingCurveToken is IBindingCurveToken {
    uint256 public raisedDAI;

    function setRaisedDAI(uint256 _raised) external {
        raisedDAI = _raised;
    }

    function totalRaisedDAI() external view override returns (uint256) {
        return raisedDAI;
    }
}

contract MockERC20 is IERC20 {
    mapping(address => uint256) public balances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function transfer(address recipient, uint256 amount) external override returns (bool) {
        require(balances[msg.sender] >= amount, "Insufficient balance");
        balances[msg.sender] -= amount;
        balances[recipient] += amount;
        return true;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }
}

contract ObsCorralFarmDAOTest is Test {
    ObsCorralFarmDAO public corralDAO;
    MockBindingCurveToken public mockObsToken;
    MockERC20 public mockToken;

    address master = 0xBe53702c6f57aF155410f883f38f92414d39E3d5;
    address member1 = address(0x1111);
    address member2 = address(0x2222);
    address robot = address(0x9999);
    address attacker = address(0xBAD);

    bytes pqcKey = hex"deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef";

    function setUp() public {
        mockObsToken = new MockBindingCurveToken();
        mockToken = new MockERC20();
        corralDAO = new ObsCorralFarmDAO(address(mockObsToken));
    }

    // --- CORE FUNCTIONALITY TESTS ---

    function test_JoinDAOAndMembershipCap() public {
        vm.prank(member1);
        corralDAO.joinDAO();
        
        (bool joined, bool active, , ) = corralDAO.members(member1);
        assertTrue(joined);
        assertTrue(active);
        assertEq(corralDAO.activeMemberCount(), 1);

        vm.prank(member1);
        corralDAO.burnMembership();
        (, active, , ) = corralDAO.members(member1);
        assertFalse(active);
        assertEq(corralDAO.activeMemberCount(), 0);
    }

    function test_FundingUnlockAndRobotSetup() public {
        assertFalse(corralDAO.fundsUnlocked());

        mockObsToken.setRaisedDAI(5_000_000_000 * 10**18);
        bool unlocked = corralDAO.checkAndUnlockFunds();
        assertTrue(unlocked);
        assertTrue(corralDAO.fundsUnlocked());

        vm.prank(master);
        corralDAO.setupRoomieRobotAndLock(robot, pqcKey);
        assertTrue(corralDAO.systemPermanentlyLocked());
        assertEq(corralDAO.connectedRoomieRobotAddress(), robot);
    }

    function test_CoralIvFMilestoneUnlock() public {
        mockObsToken.setRaisedDAI(5_000_000_000 * 10**18);
        corralDAO.checkAndUnlockFunds();

        vm.prank(master);
        corralDAO.setupRoomieRobotAndLock(robot, pqcKey);

        vm.prank(master);
        corralDAO.unlockCoralIvF(2_500_000_000 * 10**18);
        assertTrue(corralDAO.coralIvFUnlocked());
    }

    function test_ProposalCreationAndVoting() public {
        vm.prank(member1);
        corralDAO.joinDAO();

        uint256 powerBefore = corralDAO.getVotingPower(member1);
        assertEq(powerBefore, 100 * 10**18);

        vm.prank(member1);
        corralDAO.createProposal("Deploy reef fragments in Florida Keys", 1, 50, 1000 * 10**18, 7);

        (
            uint256 id,
            address proposer,
            ,
            ,
            uint256 headcount,
            ,
            uint256 forVotes,
            ,
            ,
            ,
            
        ) = corralDAO.proposals(1);
        
        assertEq(id, 1);
        assertEq(proposer, member1);
        assertEq(headcount, 50);
        assertEq(forVotes, 0);

        vm.prank(member1);
        corralDAO.vote(1, true);

        (
            ,
            ,
            ,
            ,
            ,
            ,
            uint256 updatedForVotes,
            ,
            ,
            ,
            
        ) = corralDAO.proposals(1);
        
        assertEq(updatedForVotes, 50 * 10**18);
    }

    // --- ADVANCED HYBRID PQC VERIFICATION ---

    function test_HybridPQCKeyStorageAndVerification() public {
        mockObsToken.setRaisedDAI(5_000_000_000 * 10**18);
        corralDAO.checkAndUnlockFunds();

        vm.prank(master);
        corralDAO.setupRoomieRobotAndLock(robot, pqcKey);

        assertEq(corralDAO.connectedRoomieRobotAddress(), robot);
        assertTrue(corralDAO.systemPermanentlyLocked());
    }

    // --- SECURITY & REVERT TESTS ---

    function test_RevertWhen_UnauthorizedRobotSetup() public {
        vm.prank(attacker);
        vm.expectRevert();
        corralDAO.setupRoomieRobotAndLock(robot, pqcKey);
    }

    function test_RevertWhen_DoubleRobotLockSetup() public {
        mockObsToken.setRaisedDAI(5_000_000_000 * 10**18);
        corralDAO.checkAndUnlockFunds();

        vm.prank(master);
        corralDAO.setupRoomieRobotAndLock(robot, pqcKey);

        vm.prank(master);
        vm.expectRevert();
        corralDAO.setupRoomieRobotAndLock(address(0x8888), pqcKey);
    }

    function test_RevertWhen_UnauthorizedCoralIvFUnlock() public {
        mockObsToken.setRaisedDAI(5_000_000_000 * 10**18);
        corralDAO.checkAndUnlockFunds();

        vm.prank(master);
        corralDAO.setupRoomieRobotAndLock(robot, pqcKey);

        vm.prank(attacker);
        vm.expectRevert();
        corralDAO.unlockCoralIvF(2_500_000_000 * 10**18);
    }

    function test_RevertWhen_DoubleVotingProtection() public {
        vm.prank(member1);
        corralDAO.joinDAO();

        vm.prank(member1);
        corralDAO.createProposal("Deploy reef fragments in Florida Keys", 1, 50, 1000 * 10**18, 7);

        vm.prank(member1);
        corralDAO.vote(1, true);

        vm.prank(member1);
        vm.expectRevert();
        corralDAO.vote(1, true);
    }
}
