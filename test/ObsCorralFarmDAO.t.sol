// SPDX-License-Identifier: AGPLv3-3.0
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../contracts/ObsCorralFarmDAO.sol";

contract MockBindingCurve is IBindingCurveToken {
    uint256 public raisedDAI;
    function setRaisedDAI(uint256 _raisedDAI) external { raisedDAI = _raisedDAI; }
    function totalRaisedDAI() external view override returns (uint256) { return raisedDAI; }
}

contract MockERC20Vault is IERC20 {
    mapping(address => uint256) public balances;
    mapping(address => mapping(address => uint256)) public allowances;

    function mint(address to, uint256 amount) external { balances[to] += amount; }

    function approve(address spender, uint256 amount) external override returns (bool) {
        allowances[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address recipient, uint256 amount) external override returns (bool) {
        require(balances[msg.sender] >= amount, "Insufficient balance");
        balances[msg.sender] -= amount;
        balances[recipient] += amount;
        return true;
    }

    function transferFrom(address sender, address recipient, uint256 amount) external override returns (bool) {
        require(balances[sender] >= amount, "Insufficient balance");
        require(allowances[sender][msg.sender] >= amount, "Insufficient allowance");
        allowances[sender][msg.sender] -= amount;
        balances[sender] -= amount;
        balances[recipient] += amount;
        return true;
    }

    function balanceOf(address account) external view override returns (uint256) { return balances[account]; }
}

contract ObsCorralFarmDAOTest is Test {
    ObsCorralFarmDAO dao;
    MockBindingCurve bindingCurve;
    MockERC20Vault vaultToken;

    address constant OBS_TOKEN_ADDR = 0x2D8760e2877148d239a54952A458710553B2B54b;
    address masterController = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    address roomieBot = address(0x888);
    bytes initialDaoPqcKey = hex"feedfacefeedface";
    bytes roomiePqcKey = hex"deadbeefdeadbeef";

    function setUp() public {
        vaultToken = new MockERC20Vault();
        bindingCurve = new MockBindingCurve();

        vm.etch(OBS_TOKEN_ADDR, address(bindingCurve).code);
        bindingCurve = MockBindingCurve(OBS_TOKEN_ADDR);

        dao = new ObsCorralFarmDAO(address(vaultToken), initialDaoPqcKey);
    }

    function test_ConstantsAreCorrect() public view {
        assertEq(dao.MASTER_CONTROLLER_WALLET(), masterController);
        assertEq(dao.OBS_TOKEN_ADDRESS(), OBS_TOKEN_ADDR);
        assertEq(dao.FUNDING_GOAL_DAI(), 5_000_000_000 * 10**18);
        assertEq(dao.MONTHLY_LP_GRANT(), 100 * 10**18);
        assertEq(dao.PROPOSAL_COST(), 50 * 10**18);
        assertEq(dao.MAX_MEMBERS(), 20_000);
        assertEq(dao.CORRAL_TARGET_INDEX(), 100000 * 10**18);
        assertEq(dao.ROBOT_AUTH_INTERVAL(), 60 days);
    }

    function test_MasterControllerAutoEnrolled() public view {
        (bool joined, bool active, bool scuba, , ) = dao.members(masterController);
        assertTrue(joined);
        assertTrue(active);
        assertTrue(scuba);
        assertEq(dao.activeMemberCount(), 1);
        assertEq(dao.getVotingPower(masterController), 100 * 10**18);
    }

    function test_MemberJoinAndBurn() public {
        address diver = address(0x222);
        vm.prank(diver);
        dao.joinDAO();

        (bool joined, bool active, , , ) = dao.members(diver);
        assertTrue(joined);
        assertTrue(active);
        assertEq(dao.getVotingPower(diver), 100 * 10**18);
        assertEq(dao.activeMemberCount(), 2);

        vm.prank(diver);
        dao.burnMembership();

        (, bool activeAfterBurn, , , ) = dao.members(diver);
        assertFalse(activeAfterBurn);
        assertEq(dao.activeMemberCount(), 1);
    }

    function test_CannotBurnMasterMembership() public {
        vm.prank(masterController);
        vm.expectRevert("Master controller cannot burn founding membership");
        dao.burnMembership();
    }

    function test_CannotJoinTwice() public {
        address diver = address(0x222);
        vm.prank(diver);
        dao.joinDAO();
        vm.prank(diver);
        vm.expectRevert("Already a member");
        dao.joinDAO();
    }

    function test_MaxMembersEnforced() public {
        bytes32 slot2 = bytes32(uint256(2));
        vm.store(address(dao), slot2, bytes32(uint256(20000)));

        assertEq(dao.activeMemberCount(), 20000);

        vm.prank(address(0x10000));
        vm.expectRevert("Max 20k members reached");
        dao.joinDAO();
    }

    function test_ScubaCertification() public {
        address diver = address(0x222);
        vm.prank(diver);
        dao.joinDAO();

        vm.prank(masterController);
        dao.verifyScubaCertification(diver);

        (, , bool scuba, , ) = dao.members(diver);
        assertTrue(scuba);
    }

    function test_MonthlyLPExpiration() public {
        address diver = address(0x222);
        vm.prank(diver);
        dao.joinDAO();

        assertEq(dao.getVotingPower(diver), 100 * 10**18);

        vm.warp(block.timestamp + 30 days);

        assertEq(dao.getVotingPower(diver), 0);

        vm.prank(diver);
        dao.claimMonthlyLP();
        assertEq(dao.getVotingPower(diver), 100 * 10**18);
    }

    function test_CannotClaimLPTwicePerMonth() public {
        address diver = address(0x222);
        vm.prank(diver);
        dao.joinDAO();

        vm.prank(diver);
        vm.expectRevert("Already claimed for this month");
        dao.claimMonthlyLP();
    }

    function test_ProposalCreationCosts50LP() public {
        address diver = address(0x222);
        vm.prank(diver);
        dao.joinDAO();

        assertEq(dao.getVotingPower(diver), 100 * 10**18);

        vm.prank(diver);
        dao.createProposal("Florida Keys Reef Restoration", 1, 450, 1000 ether, 30);

        assertEq(dao.getVotingPower(diver), 50 * 10**18);
        assertEq(dao.proposalCount(), 1);
    }

    function test_VotingUsesAllRemainingLP() public {
        address diver = address(0x222);
        vm.prank(diver);
        dao.joinDAO();

        vm.prank(diver);
        dao.createProposal("Test proposal", 1, 100, 500 ether, 30);

        vm.prank(diver);
        dao.vote(1, true);

        assertEq(dao.getVotingPower(diver), 0);

        (, , , , , , uint256 forVotes, , , , ) = dao.proposals(1);
        assertEq(forVotes, 50 * 10**18);
    }

    function test_VoteAgainst() public {
        address diver = address(0x222);
        vm.prank(diver);
        dao.joinDAO();

        vm.prank(diver);
        dao.createProposal("Bad proposal", 1, 100, 500 ether, 30);

        vm.prank(diver);
        dao.vote(1, false);

        (, , , , , , , uint256 againstVotes, , , ) = dao.proposals(1);
        assertEq(againstVotes, 50 * 10**18);
    }

    function test_CannotVoteTwice() public {
        address diver = address(0x222);
        vm.prank(diver);
        dao.joinDAO();

        vm.prank(diver);
        dao.createProposal("Test", 1, 100, 500 ether, 30);

        vm.prank(diver);
        dao.vote(1, true);

        vm.prank(diver);
        vm.expectRevert("Already voted");
        dao.vote(1, true);
    }

    function test_CannotVoteAfterDeadline() public {
        address diver = address(0x222);
        vm.prank(diver);
        dao.joinDAO();

        vm.prank(diver);
        dao.createProposal("Test", 1, 100, 500 ether, 1);

        vm.warp(block.timestamp + 2 days);

        vm.prank(diver);
        vm.expectRevert("Ended");
        dao.vote(1, true);
    }

    function test_CannotCreateProposalWithInsufficientLP() public {
        address diver = address(0x222);
        vm.prank(diver);
        dao.joinDAO();

        vm.prank(diver);
        dao.createProposal("First", 1, 100, 500 ether, 30);

        vm.prank(diver);
        dao.createProposal("Second", 1, 100, 500 ether, 30);

        vm.prank(diver);
        vm.expectRevert("Insufficient active monthly LP tokens");
        dao.createProposal("Third", 1, 100, 500 ether, 30);
    }

    function test_FundsUnlockAt5BillionDAI() public {
        assertFalse(dao.fundsUnlocked());

        bindingCurve.setRaisedDAI(4_999_999_999 * 10**18);
        dao.checkAndUnlockFunds();
        assertFalse(dao.fundsUnlocked());

        bindingCurve.setRaisedDAI(5_000_000_000 * 10**18);
        dao.checkAndUnlockFunds();
        assertTrue(dao.fundsUnlocked());
    }

    function test_SetupRoomieRobotImmediatelyAfterDeploy() public {
        vm.prank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, roomiePqcKey);

        assertEq(dao.connectedRoomieRobotAddress(), roomieBot);
        assertTrue(dao.systemPermanentlyLocked());
        assertEq(dao.roomiePqcPublicKey(), roomiePqcKey);
    }

    function test_RobotConfigUpdateRevocation() public {
        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, roomiePqcKey);
        dao.revokeRobotConfigUpdates();
        vm.stopPrank();

        assertFalse(dao.robotConfigUpdatable());

        vm.prank(masterController);
        vm.expectRevert("Robot configuration updates permanently locked");
        dao.setupRoomieRobotAndLock(address(0x999), hex"aabb");
    }

    function test_MakeContractImmutable() public {
        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, roomiePqcKey);
        dao.makeContractImmutable();
        vm.stopPrank();

        assertFalse(dao.robotConfigUpdatable());
        assertTrue(dao.systemPermanentlyLocked());

        vm.prank(masterController);
        vm.expectRevert("Robot configuration updates permanently locked");
        dao.setupRoomieRobotAndLock(address(0x999), hex"aabb");
    }

    function test_Robot2MonthAuthorizationTimeout() public {
        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, roomiePqcKey);
        vm.stopPrank();

        vm.prank(roomieBot);
        vm.expectRevert("Robot authorization: must wait 2 months between approvals");
        dao.robotAuthorizeProjectFunds();

        vm.warp(block.timestamp + 60 days);

        vm.prank(roomieBot);
        dao.robotAuthorizeProjectFunds();
        assertEq(dao.lastRobotAuthorizationTimestamp(), block.timestamp);

        vm.prank(roomieBot);
        vm.expectRevert("Robot authorization: must wait 2 months between approvals");
        dao.robotAuthorizeProjectFunds();

        vm.warp(block.timestamp + 60 days);
        vm.prank(roomieBot);
        dao.robotAuthorizeProjectFunds();
    }

    function test_RobotOperationsRequireFundsUnlocked() public {
        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, roomiePqcKey);
        vm.stopPrank();

        vm.prank(roomieBot);
        vm.expectRevert("Vault funds not unlocked via bonding curve");
        dao.executeRobotOperationsWithPQC(address(0x111), 100 ether, 0, "test", hex"aabb");
    }

    function test_RobotOperationsRequireSystemLocked() public {
        bindingCurve.setRaisedDAI(5_000_000_000 * 10**18);
        dao.checkAndUnlockFunds();

        vm.prank(roomieBot);
        vm.expectRevert("System not locked");
        dao.executeRobotOperationsWithPQC(address(0x111), 100 ether, 0, "test", hex"aabb");
    }

    function test_VaultBalanceAndDeposit() public {
        vaultToken.mint(address(0x222), 1000 ether);

        vm.prank(address(0x222));
        vaultToken.approve(address(dao), 500 ether);

        vm.prank(address(0x222));
        dao.depositObsToVault(500 ether);

        assertEq(dao.getVaultBalance(), 500 ether);
    }

    function test_CoralIVFFeature() public {
        bindingCurve.setRaisedDAI(5_000_000_000 * 10**18);
        dao.checkAndUnlockFunds();
        assertTrue(dao.fundsUnlocked());

        assertFalse(dao.coralIvFUnlocked());

        vm.prank(masterController);
        dao.unlockCoralIvF();
        assertTrue(dao.coralIvFUnlocked());
    }

    function test_CoralIVFRequiresFundsUnlocked() public {
        vm.prank(masterController);
        vm.expectRevert("Funds not unlocked via 5B DAI bonding curve");
        dao.unlockCoralIvF();
    }

    function test_MultipleProposalsAndVoting() public {
        address diver1 = address(0x222);
        address diver2 = address(0x333);

        vm.prank(diver1);
        dao.joinDAO();
        vm.prank(diver2);
        dao.joinDAO();

        vm.prank(diver1);
        dao.createProposal("Proposal A", 1, 200, 800 ether, 30);
        vm.prank(diver2);
        dao.createProposal("Proposal B", 2, 150, 600 ether, 30);

        vm.prank(diver1);
        dao.vote(1, true);
        vm.prank(diver2);
        dao.vote(1, false);

        (, , , , , , uint256 forVotes, uint256 againstVotes, , , ) = dao.proposals(1);
        assertEq(forVotes, 50 * 10**18);
        assertEq(againstVotes, 50 * 10**18);
    }

    function test_CorralLogisticsDeploymentTracking() public {
        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, roomiePqcKey);
        vm.stopPrank();

        assertEq(dao.deploymentCount(), 0);
        assertEq(dao.totalCoralFragmentsDeployed(), 0);
    }

    function test_CorralTargetEnforcement() public {
        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, roomiePqcKey);
        vm.stopPrank();

        assertFalse(dao.corralTargetReached());
        assertEq(dao.verifiedCurrentCorralIndex(), 0);
    }

    function test_DAOGovernanceNonce() public {
        assertEq(dao.getDAOGovernanceNonce(), 0);

        vm.prank(masterController);
        dao.incrementDAOGovernanceNonce();
        assertEq(dao.getDAOGovernanceNonce(), 1);
    }
}
