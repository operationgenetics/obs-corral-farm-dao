// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/ObsCorralFarmDAO.sol";

/// @dev Stand-in for the real OBS token: ERC20 surface + bonding-curve oracle.
contract MockOBS {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalRaisedDAI;
    bool public oracleReverts;

    function setRaised(uint256 v) external {
        totalRaisedDAI = v;
    }

    function setOracleReverts(bool v) external {
        oracleReverts = v;
    }

    function mint(address to, uint256 a) external {
        balanceOf[to] += a;
    }

    function approve(address s, uint256 a) external returns (bool) {
        allowance[msg.sender][s] = a;
        return true;
    }

    function transfer(address to, uint256 a) external returns (bool) {
        require(balanceOf[msg.sender] >= a, "bal");
        balanceOf[msg.sender] -= a;
        balanceOf[to] += a;
        return true;
    }

    function transferFrom(address f, address t, uint256 a) external returns (bool) {
        require(balanceOf[f] >= a && allowance[f][msg.sender] >= a, "bal/allow");
        allowance[f][msg.sender] -= a;
        balanceOf[f] -= a;
        balanceOf[t] += a;
        return true;
    }
}

/// @dev Oracle that always reverts, to prove it cannot brick the DAO.
contract RevertingOracle {
    function totalRaisedDAI() external pure returns (uint256) {
        revert("no oracle");
    }

    function balanceOf(address) external pure returns (uint256) {
        return 0;
    }
}

contract MockPQCVerifier is IPQCVerifier {
    bool public ok = true;

    function set(bool v) external {
        ok = v;
    }

    function verify(bytes32, bytes calldata, bytes calldata) external view returns (bool) {
        return ok;
    }
}

/// @dev Non-standard ERC20: returns NOTHING from transfer/transferFrom (USDT-style).
contract MockOBSNoReturn {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalRaisedDAI;

    function setRaised(uint256 v) external {
        totalRaisedDAI = v;
    }

    function mint(address to, uint256 a) external {
        balanceOf[to] += a;
    }

    function approve(address sp, uint256 a) external {
        allowance[msg.sender][sp] = a;
    }

    function transfer(address to, uint256 a) external {
        require(balanceOf[msg.sender] >= a, "bal");
        balanceOf[msg.sender] -= a;
        balanceOf[to] += a;
    }

    function transferFrom(address f, address t, uint256 a) external {
        require(balanceOf[f] >= a && allowance[f][msg.sender] >= a, "bal/allow");
        allowance[f][msg.sender] -= a;
        balanceOf[f] -= a;
        balanceOf[t] += a;
    }
}

/// @dev Token that calls back into the DAO on transfer, to probe the guard.
contract ReentrantOBS {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalRaisedDAI;
    address public dao;
    bool public tripped;
    bool public reentryReverted;

    function setRaised(uint256 v) external {
        totalRaisedDAI = v;
    }

    function setDao(address d) external {
        dao = d;
    }

    function mint(address to, uint256 a) external {
        balanceOf[to] += a;
    }

    function approve(address sp, uint256 a) external returns (bool) {
        allowance[msg.sender][sp] = a;
        return true;
    }

    function transferFrom(address, address, uint256) external pure returns (bool) {
        return true;
    }

    function transfer(address to, uint256 a) external returns (bool) {
        require(balanceOf[msg.sender] >= a, "bal");
        balanceOf[msg.sender] -= a;
        balanceOf[to] += a;
        if (!tripped && dao != address(0)) {
            tripped = true;
            (bool ok,) = dao.call(
                abi.encodeWithSignature("robotCompleteMilestone(uint256,string,uint256,bytes)", 1, "re", 0, "")
            );
            reentryReverted = !ok;
        }
        return true;
    }
}

contract ObsCorralFarmDAOTest is Test {
    ObsCorralFarmDAO dao;
    MockOBS obs;
    MockPQCVerifier pqc;

    address constant MASTER = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    address constant OBS_ADDR = 0x57f77AeD5605Be539C055A56fB267D38d794Ec4A;
    address constant VERIFIER_ADDR = 0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588;

    Vm.Wallet robotW;
    address robot;
    bytes robotEcdsaPub;
    bytes constant PQC_KEY = hex"a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6";
    bytes constant PQC_SIG = hex"deadbeefcafebabe0011223344556677";

    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address carol = address(0xCAB01);
    address payee = address(0xBEEF);

    function setUp() public {
        vm.warp(365 days);
        vm.roll(1000);

        // Put the mock OBS token at the hardcoded address the DAO expects.
        MockOBS impl = new MockOBS();
        vm.etch(OBS_ADDR, address(impl).code);
        obs = MockOBS(OBS_ADDR);

        // Put a mock PQC verifier at the hardcoded default verifier address.
        MockPQCVerifier vImpl = new MockPQCVerifier();
        vm.etch(VERIFIER_ADDR, address(vImpl).code);
        pqc = MockPQCVerifier(VERIFIER_ADDR);
        pqc.set(true);

        dao = new ObsCorralFarmDAO();

        robotW = vm.createWallet("roomie-mcu");
        robot = robotW.addr;
        robotEcdsaPub = abi.encodePacked(bytes32(robotW.publicKeyX), bytes32(robotW.publicKeyY));
    }

    /*//////////////////// helpers ////////////////////*/

    function _join(address who) internal {
        vm.prank(who);
        dao.joinDAO();
    }

    function _hybrid(bytes32 msgHash, bytes memory pqcSig, bytes memory pqcKey) internal view returns (bytes memory) {
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", msgHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(robotW.privateKey, digest);
        return abi.encodePacked(r, s, v, uint16(pqcSig.length), pqcSig, uint16(pqcKey.length), pqcKey);
    }

    /// @dev Commit in an earlier block, as the reveal path requires.
    function _commit(bytes32 msgHash, bytes memory pqcSig, bytes memory pqcKey) internal {
        bytes32 c = keccak256(abi.encode(robot, msgHash, keccak256(pqcSig), keccak256(pqcKey)));
        dao.commitPQCSignature(c);
        vm.roll(block.number + 1);
    }

    function _sigFor(bytes32 msgHash) internal returns (bytes memory) {
        _commit(msgHash, PQC_SIG, PQC_KEY);
        return _hybrid(msgHash, PQC_SIG, PQC_KEY);
    }

    function _setupRobot() internal {
        vm.prank(MASTER);
        dao.setupRoomieRobotAndLock(robot, robotEcdsaPub, PQC_KEY);
    }

    function _seal() internal {
        _setupRobot();
        vm.prank(MASTER);
        dao.revokeUpdatesAndSealForever();
    }

    function _authHash(uint256 nonce) internal view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(dao), "AUTH", nonce));
    }

    function _authorize() internal {
        vm.warp(vm.getBlockTimestamp() + 61 days);
        uint256 n = dao.robotNonce();
        dao.robotAuthorizeSpending(n, _sigFor(_authHash(n)));
    }

    /// @dev Full path: fund vault, unlock at goal, seal, authorize.
    function _readyToSpend(uint256 vaultAmount) internal {
        obs.mint(address(dao), vaultAmount);
        obs.setRaised(dao.FUNDING_GOAL_DAI());
        dao.checkAndUnlockFunds();
        _seal();
        _authorize();
    }

    /// @dev Create a proposal that passes, using enough members to clear quorum.
    function _passedProposal(ObsCorralFarmDAO.Category cat, uint256 budget, uint8 milestones)
        internal
        returns (uint256 id)
    {
        _join(alice);
        _join(bob);
        _join(carol);
        vm.prank(alice);
        id = dao.createProposal("mission", cat, payee, 7, 100, budget, milestones, 7);
        vm.prank(alice);
        dao.vote(id, true, 50e18);
        vm.prank(bob);
        dao.vote(id, true, 100e18);
        vm.prank(carol);
        dao.vote(id, true, 100e18);
        vm.warp(vm.getBlockTimestamp() + 8 days);
        dao.finalizeProposal(id);
    }

    /*//////////////////// hardcoded charter ////////////////////*/

    function test_HardcodedAddressesAndRules() public view {
        assertEq(dao.OBS_TOKEN(), OBS_ADDR, "OBS token address");
        assertEq(dao.DEFAULT_PQC_VERIFIER(), VERIFIER_ADDR, "default PQC verifier");
        assertEq(address(dao.pqcVerifier()), VERIFIER_ADDR, "verifier wired at deploy");
        assertEq(dao.MASTER_CONTROLLER_WALLET(), MASTER, "master wallet");
        assertEq(address(dao.CURVE()), OBS_ADDR, "bonding curve == OBS token");
        assertEq(address(dao.VAULT_TOKEN()), OBS_ADDR, "vault asset == OBS token");
        assertEq(dao.FUNDING_GOAL_DAI(), 5_000_000_000e18, "5B DAI goal");
        assertEq(dao.MONTHLY_LP_GRANT(), 100e18, "100 LP/month");
        assertEq(dao.PROPOSAL_COST(), 50e18, "50 LP per proposal");
        assertEq(dao.MAX_MEMBERS(), 20_000, "20k member cap");
        assertEq(dao.ROBOT_AUTH_INTERVAL(), 60 days, "2-month reauth");
        assertEq(dao.IVF_RESERVE_BPS(), 1500, "coral IVF reserve");
        assertEq(dao.HQ_LOCATION(), "Tucson, Arizona - largest coral facility on earth");
    }

    /// @dev The constructor takes no arguments: deploy is file path + signature only.
    function test_ConstructorTakesNoArguments() public {
        ObsCorralFarmDAO fresh = new ObsCorralFarmDAO();
        assertEq(fresh.OBS_TOKEN(), OBS_ADDR);
        assertTrue(fresh.activeMemberCount() == 1, "master auto-enrolled");
    }

    /*//////////////////// membership ////////////////////*/

    function test_JoinAndBurnMembership() public {
        _join(alice);
        (bool joined, bool active,,) = dao.members(alice);
        assertTrue(joined && active);
        assertEq(dao.activeMemberCount(), 2);

        vm.prank(alice);
        dao.burnMembership();
        (, active,,) = dao.members(alice);
        assertFalse(active, "seat burned");
        assertEq(dao.activeMemberCount(), 1, "seat freed for another");
    }

    /// @dev There is no kick function. Prove no selector can deactivate someone else.
    function test_NoKickFunctionExists() public {
        _join(alice);
        vm.prank(MASTER);
        vm.expectRevert();
        (bool ok,) = address(dao).call(abi.encodeWithSignature("kick(address)", alice));
        ok;
        (, bool active,,) = dao.members(alice);
        assertTrue(active, "master cannot remove a member");
    }

    function test_CannotJoinTwice() public {
        _join(alice);
        vm.prank(alice);
        vm.expectRevert(ObsCorralFarmDAO.AlreadyMember.selector);
        dao.joinDAO();
    }

    /// @dev The ABI says joinDAO() is non-payable and the bytecode agrees: any
    ///      attached ETH reverts. Callers (UI included) must send value 0.
    function test_JoinDAORejectsETH() public {
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool ok,) = address(dao).call{value: 1 wei}(abi.encodeWithSignature("joinDAO()"));
        assertFalse(ok, "joinDAO must reject ETH");
        (bool joined,,,) = dao.members(alice);
        assertFalse(joined, "rejected call must not enroll");
    }

    function test_MaxMembersEnforced() public {
        // activeMemberCount lives in slot 2; 20k real joins would blow the gas budget
        vm.store(address(dao), bytes32(uint256(2)), bytes32(dao.MAX_MEMBERS()));
        assertEq(dao.activeMemberCount(), 20_000);
        vm.prank(alice);
        vm.expectRevert(ObsCorralFarmDAO.DaoFull.selector);
        dao.joinDAO();
    }

    /*//////////////////// monthly LP ////////////////////*/

    function test_LPIssuedOnJoinAndExpiresMonthly() public {
        _join(alice);
        assertEq(dao.votingPower(alice), 100e18, "100 LP on join");

        vm.warp(vm.getBlockTimestamp() + 31 days);
        assertEq(dao.votingPower(alice), 0, "unused LP expired at month rollover");

        vm.prank(alice);
        dao.claimMonthlyLP();
        assertEq(dao.votingPower(alice), 100e18, "fresh 100 LP next month");
    }

    function test_CannotClaimLPTwiceInAMonth() public {
        _join(alice);
        vm.prank(alice);
        vm.expectRevert(ObsCorralFarmDAO.AlreadyClaimed.selector);
        dao.claimMonthlyLP();
    }

    /*//////////////////// proposals & weighted voting ////////////////////*/

    function test_ProposalCosts50LP() public {
        _join(alice);
        vm.prank(alice);
        dao.createProposal("reef site", ObsCorralFarmDAO.Category.Reef, payee, 1, 50, 0, 0, 7);
        assertEq(dao.votingPower(alice), 50e18, "100 - 50 LP");
    }

    function test_CannotProposeWithoutEnoughLP() public {
        _join(alice);
        vm.startPrank(alice);
        dao.createProposal("a", ObsCorralFarmDAO.Category.Reef, payee, 1, 10, 0, 0, 7);
        dao.createProposal("b", ObsCorralFarmDAO.Category.Reef, payee, 1, 10, 0, 0, 7);
        assertEq(dao.votingPower(alice), 0, "100 LP funded exactly two proposals");
        vm.expectRevert(ObsCorralFarmDAO.InsufficientLP.selector);
        dao.createProposal("c", ObsCorralFarmDAO.Category.Reef, payee, 1, 10, 0, 0, 7);
        vm.stopPrank();
    }

    /// @dev 1 LP == 1 vote, splittable across proposals.
    function test_WeightedVotingIsSplittableOneToOne() public {
        _join(alice);
        vm.startPrank(alice);
        uint256 p1 = dao.createProposal("p1", ObsCorralFarmDAO.Category.Reef, payee, 1, 10, 0, 0, 7);
        vm.stopPrank();

        _join(bob); // bob has a full 100 LP
        vm.startPrank(bob);
        uint256 p2 = dao.createProposal("p2", ObsCorralFarmDAO.Category.Reef, payee, 2, 10, 0, 0, 7);
        dao.vote(p1, true, 30e18);
        dao.vote(p2, false, 20e18);
        vm.stopPrank();

        (,,,,,,,,,,, uint256 f1,,) = dao.proposals(p1);
        (,,,,,,,,,,,, uint256 a2,) = dao.proposals(p2);
        assertEq(f1, 30e18, "30 LP == 30 votes");
        assertEq(a2, 20e18, "20 LP == 20 votes");
        assertEq(dao.votingPower(bob), 0, "100 - 50 proposal - 30 - 20");
    }

    function test_CannotVoteMoreLPThanHeld() public {
        _join(alice);
        uint256 id = _openProposal(alice);
        vm.prank(alice);
        vm.expectRevert(ObsCorralFarmDAO.InsufficientLP.selector);
        dao.vote(id, true, 51e18); // only 50 LP left after proposing
    }

    function test_VoteDirectionLockedPerProposal() public {
        _join(alice);
        uint256 id = _openProposal(alice);
        vm.startPrank(alice);
        dao.vote(id, true, 10e18);
        vm.expectRevert(ObsCorralFarmDAO.DirectionLocked.selector);
        dao.vote(id, false, 10e18);
        dao.vote(id, true, 10e18); // same direction is fine
        vm.stopPrank();
        assertEq(dao.stakedOn(id, alice), 20e18);
    }

    function _openProposal(address who) internal returns (uint256) {
        vm.prank(who);
        return dao.createProposal("p", ObsCorralFarmDAO.Category.Reef, payee, 1, 10, 0, 0, 7);
    }

    function test_CannotVoteAfterDeadline() public {
        _join(alice);
        uint256 id = _openProposal(alice);
        vm.warp(vm.getBlockTimestamp() + 8 days);
        vm.prank(alice);
        vm.expectRevert(ObsCorralFarmDAO.VotingClosed.selector);
        dao.vote(id, true, 10e18);
    }

    function test_FinalizeRequiresQuorumAndMajority() public {
        _join(alice);
        uint256 id = _openProposal(alice);
        vm.prank(alice);
        dao.vote(id, true, 10e18); // below MIN_QUORUM_LP of 100 LP
        vm.warp(vm.getBlockTimestamp() + 8 days);
        dao.finalizeProposal(id);
        (,,,, bool passed,,,,,,,,,) = dao.proposals(id);
        assertFalse(passed, "quorum not met");
    }

    function test_ProposalPassesWithQuorum() public {
        uint256 id = _passedProposal(ObsCorralFarmDAO.Category.Reef, 0, 0);
        (,,,, bool passed,,,,,,,,,) = dao.proposals(id);
        assertTrue(passed, "quorum + majority");
    }

    /// @dev Regression: ProposalCreated and Voted are LOG3 (2 indexed topics).
    ///      Off-chain decoders key off these topic slots, not stale ABI flags.
    function test_ProposalAndVoteEventsEmitTwoIndexedTopics() public {
        _join(alice);
        vm.recordLogs();
        vm.prank(alice);
        uint256 id = dao.createProposal("p", ObsCorralFarmDAO.Category.Reef, payee, 1, 10, 1e18, 2, 7);
        vm.prank(alice);
        dao.vote(id, true, 10e18);

        bytes32 createSig = keccak256("ProposalCreated(uint256,address,uint8,uint256,uint256)");
        bytes32 voteSig = keccak256("Voted(uint256,address,bool,uint256)");
        bool sawCreate;
        bool sawVote;
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            Vm.Log memory l = logs[i];
            if (l.topics[0] == createSig) {
                sawCreate = true;
                assertEq(l.topics.length, 3, "ProposalCreated is LOG3");
                assertEq(uint256(l.topics[1]), id, "id in topic1");
                assertEq(address(uint160(uint256(l.topics[2]))), alice, "proposer in topic2");
            } else if (l.topics[0] == voteSig) {
                sawVote = true;
                assertEq(l.topics.length, 3, "Voted is LOG3");
                assertEq(uint256(l.topics[1]), id, "id in topic1");
                assertEq(address(uint160(uint256(l.topics[2]))), alice, "voter in topic2");
            }
        }
        assertTrue(sawCreate && sawVote, "both events emitted");
    }

    /// @dev Regression: finalization is a LOG2 event whose topic1 is the proposal id,
    ///      so an API can flip the proposal from open to finalized unambiguously.
    function test_FinalizeEventCarriesIdAndLifecycleFlip() public {
        _join(alice);
        uint256 id = _openProposal(alice);
        _join(bob);
        vm.prank(bob);
        dao.vote(id, true, 100e18);
        vm.warp(vm.getBlockTimestamp() + 8 days);

        vm.recordLogs();
        dao.finalizeProposal(id);
        bytes32 sig = keccak256("ProposalFinalized(uint256,bool,uint256,uint256,uint256)");
        bool saw;
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] == sig) {
                saw = true;
                assertEq(logs[i].topics.length, 2, "ProposalFinalized is LOG2");
                assertEq(uint256(logs[i].topics[1]), id, "id in topic1");
            }
        }
        assertTrue(saw, "finalize event emitted");
        (,,, bool finalized, bool passed,,,,,,,,,) = dao.proposals(id);
        assertTrue(finalized && passed, "lifecycle finalized with a passing vote");
    }

    function test_HeadcountCappedForCongestion() public {
        _join(alice);
        vm.prank(alice);
        vm.expectRevert(ObsCorralFarmDAO.BadParams.selector);
        dao.createProposal("too many", ObsCorralFarmDAO.Category.Trip, payee, 1, 251, 0, 0, 7);
    }

    /*//////////////////// trips / scuba ////////////////////*/

    function test_TripRequiresScubaCertification() public {
        uint256 id = _passedProposal(ObsCorralFarmDAO.Category.Trip, 0, 0);
        address dave = address(0xDA7E);
        _join(dave);
        vm.prank(dave);
        vm.expectRevert(ObsCorralFarmDAO.NotCertified.selector);
        dao.enrollInTrip(id);

        vm.prank(MASTER);
        dao.verifyScubaCertification(dave);
        vm.prank(dave);
        dao.enrollInTrip(id);
        assertEq(dao.rosterOf(id).length, 1);
    }

    function test_TripRosterCappedAtVotedHeadcount() public {
        _join(alice);
        vm.prank(alice);
        uint256 id = dao.createProposal("trip", ObsCorralFarmDAO.Category.Trip, payee, 3, 1, 0, 0, 7);
        vm.prank(alice);
        dao.vote(id, true, 50e18);
        _join(carol);
        vm.prank(carol);
        dao.vote(id, true, 100e18);
        vm.warp(vm.getBlockTimestamp() + 8 days);
        dao.finalizeProposal(id);

        vm.prank(MASTER);
        dao.verifyScubaCertification(alice);
        vm.prank(alice);
        dao.enrollInTrip(id);

        _join(bob);
        vm.prank(MASTER);
        dao.verifyScubaCertification(bob);
        vm.prank(bob);
        vm.expectRevert(ObsCorralFarmDAO.TripFull.selector);
        dao.enrollInTrip(id);
    }

    /*//////////////////// vault & bonding curve ////////////////////*/

    function test_VaultHoldsOBSViaDepositAndPlainTransfer() public {
        obs.mint(alice, 1_000e18);
        vm.prank(alice);
        obs.approve(address(dao), 400e18);
        vm.prank(alice);
        dao.depositObsToVault(400e18);
        assertEq(dao.vaultBalance(), 400e18, "deposit path");

        vm.prank(alice);
        obs.transfer(address(dao), 100e18); // plain ERC20 transfer in
        assertEq(dao.vaultBalance(), 500e18, "plain transfer also lands");
    }

    function test_FundsUnlockOnlyAt5BillionDAI() public {
        obs.setRaised(4_999_999_999e18);
        dao.checkAndUnlockFunds();
        assertFalse(dao.fundsUnlocked(), "below goal stays locked");

        obs.setRaised(5_000_000_000e18);
        dao.checkAndUnlockFunds();
        assertTrue(dao.fundsUnlocked(), "unlocked at 5B DAI");
    }

    function test_RevertingOracleCannotBrickDAO() public {
        RevertingOracle bad = new RevertingOracle();
        vm.etch(OBS_ADDR, address(bad).code);
        assertFalse(dao.checkAndUnlockFunds(), "try/catch absorbs the revert");
    }

    /*//////////////////// robot setup, update, seal ////////////////////*/

    function test_SetupRobotImmediatelyAfterDeploy() public {
        _setupRobot();
        assertEq(dao.roomieRobot(), robot);
        assertTrue(dao.robotConfigured());
        assertTrue(dao.isAuthorizedSigner(robot));
        assertEq(dao.signerKeyCount(robot), 1);
    }

    function test_OnlyMasterWalletCanSetupRobot() public {
        vm.prank(alice);
        vm.expectRevert(ObsCorralFarmDAO.NotMaster.selector);
        dao.setupRoomieRobotAndLock(robot, robotEcdsaPub, PQC_KEY);
    }

    function test_EcdsaKeyMustMatchRobotAddress() public {
        bytes memory wrongPub = abi.encodePacked(bytes32(uint256(1)), bytes32(uint256(2)));
        vm.prank(MASTER);
        vm.expectRevert(ObsCorralFarmDAO.BadParams.selector);
        dao.setupRoomieRobotAndLock(robot, wrongPub, PQC_KEY);
    }

    /// @dev The real hardware key can be swapped in later; the placeholder is retired.
    function test_RobotKeyUpdatableUntilSealed() public {
        _setupRobot();
        Vm.Wallet memory realMcu = vm.createWallet("real-hardware-mcu");
        bytes memory realPub = abi.encodePacked(bytes32(realMcu.publicKeyX), bytes32(realMcu.publicKeyY));

        vm.prank(MASTER);
        dao.setupRoomieRobotAndLock(realMcu.addr, realPub, hex"99887766");

        assertEq(dao.roomieRobot(), realMcu.addr, "new MCU installed");
        assertFalse(dao.isAuthorizedSigner(robot), "stale MCU fully retired");
        (,,, bool stillActive) = dao.signerKeyAt(robot, 0);
        assertFalse(stillActive, "stale PQC key deactivated");
    }

    function test_SealRequiresRobotConfiguredFirst() public {
        vm.prank(MASTER);
        vm.expectRevert(ObsCorralFarmDAO.RobotNotSet.selector);
        dao.revokeUpdatesAndSealForever();
    }

    /// @dev After sealing, the master wallet has no powers at all.
    function test_SealingMakesContractFullyImmutable() public {
        _seal();
        assertTrue(dao.sealedForever());

        vm.startPrank(MASTER);
        vm.expectRevert(ObsCorralFarmDAO.Sealed.selector);
        dao.setupRoomieRobotAndLock(robot, robotEcdsaPub, PQC_KEY);

        vm.expectRevert(ObsCorralFarmDAO.Sealed.selector);
        dao.setPQCVerifier(address(0x1234));

        vm.expectRevert(ObsCorralFarmDAO.Sealed.selector);
        dao.verifyScubaCertification(alice);

        vm.expectRevert(ObsCorralFarmDAO.Sealed.selector);
        dao.revokeUpdatesAndSealForever();
        vm.stopPrank();
    }

    /*//////////////////// hybrid PQC signatures ////////////////////*/

    function test_HybridSignatureAcceptedViaCommitReveal() public {
        _setupRobot();
        // Explicitly disable on-chain verifier to exercise commit-reveal fallback.
        vm.prank(MASTER);
        dao.setPQCVerifier(address(0));
        vm.prank(MASTER);
        dao.revokeUpdatesAndSealForever();

        vm.warp(vm.getBlockTimestamp() + 61 days);
        uint256 n = dao.robotNonce();
        dao.robotAuthorizeSpending(n, _sigFor(_authHash(n)));
        assertTrue(dao.authorizationActive());
        assertEq(dao.robotNonce(), n + 1, "nonce advanced");
    }

    function test_HybridSignatureAcceptedViaOnChainVerifier() public {
        MockPQCVerifier v = new MockPQCVerifier();
        _setupRobot();
        vm.prank(MASTER);
        dao.setPQCVerifier(address(v));
        vm.prank(MASTER);
        dao.revokeUpdatesAndSealForever();

        vm.warp(vm.getBlockTimestamp() + 61 days);
        uint256 n = dao.robotNonce();
        // No commitment needed: the verifier contract checks the PQC signature natively.
        dao.robotAuthorizeSpending(n, _hybrid(_authHash(n), PQC_SIG, PQC_KEY));
        assertTrue(dao.authorizationActive());
    }

    function test_VerifierRejectionBlocksAction() public {
        MockPQCVerifier v = new MockPQCVerifier();
        _setupRobot();
        vm.prank(MASTER);
        dao.setPQCVerifier(address(v));
        vm.prank(MASTER);
        dao.revokeUpdatesAndSealForever();
        v.set(false);

        vm.warp(vm.getBlockTimestamp() + 61 days);
        uint256 n = dao.robotNonce();
        vm.expectRevert(ObsCorralFarmDAO.PQCFailed.selector);
        dao.robotAuthorizeSpending(n, _hybrid(_authHash(n), PQC_SIG, PQC_KEY));
    }

    /// @dev THE key regression: a bare 65-byte ECDSA signature must never pass.
    function test_EcdsaOnlySignatureIsRejected() public {
        _seal();
        vm.warp(vm.getBlockTimestamp() + 61 days);
        uint256 n = dao.robotNonce();
        bytes32 h = _authHash(n);
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", h));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(robotW.privateKey, digest);

        vm.expectRevert(ObsCorralFarmDAO.BadSignature.selector);
        dao.robotAuthorizeSpending(n, abi.encodePacked(r, s, v));
    }

    /// @dev An unregistered PQC key must not authorize anything.
    function test_UnregisteredPQCKeyIsRejected() public {
        _seal();
        vm.warp(vm.getBlockTimestamp() + 61 days);
        uint256 n = dao.robotNonce();
        bytes32 h = _authHash(n);
        bytes memory foreign = hex"ffffffffffffffff";
        _commit(h, PQC_SIG, foreign);
        vm.expectRevert(ObsCorralFarmDAO.KeyNotRegistered.selector);
        dao.robotAuthorizeSpending(n, _hybrid(h, PQC_SIG, foreign));
    }

    /// @dev Reveal without a prior-block commitment must fail (commit-reveal mode).
    function test_RevealWithoutCommitmentIsRejected() public {
        _setupRobot();
        vm.prank(MASTER);
        dao.setPQCVerifier(address(0));
        vm.prank(MASTER);
        dao.revokeUpdatesAndSealForever();

        vm.warp(vm.getBlockTimestamp() + 61 days);
        uint256 n = dao.robotNonce();
        vm.expectRevert(ObsCorralFarmDAO.PQCFailed.selector);
        dao.robotAuthorizeSpending(n, _hybrid(_authHash(n), PQC_SIG, PQC_KEY));
    }

    /// @dev Committing and revealing in the SAME block must fail (commit-reveal mode).
    function test_SameBlockCommitRevealIsRejected() public {
        _setupRobot();
        vm.prank(MASTER);
        dao.setPQCVerifier(address(0));
        vm.prank(MASTER);
        dao.revokeUpdatesAndSealForever();

        vm.warp(vm.getBlockTimestamp() + 61 days);
        uint256 n = dao.robotNonce();
        bytes32 h = _authHash(n);
        dao.commitPQCSignature(keccak256(abi.encode(robot, h, keccak256(PQC_SIG), keccak256(PQC_KEY))));
        vm.expectRevert(ObsCorralFarmDAO.PQCFailed.selector);
        dao.robotAuthorizeSpending(n, _hybrid(h, PQC_SIG, PQC_KEY));
    }

    /// @dev A signature from anyone other than the registered MCU must fail.
    function test_ForeignSignerIsRejected() public {
        _seal();
        vm.warp(vm.getBlockTimestamp() + 61 days);
        uint256 n = dao.robotNonce();
        bytes32 h = _authHash(n);
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", h));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(uint256(0xBADBAD), digest);
        vm.expectRevert(ObsCorralFarmDAO.BadSignature.selector);
        dao.robotAuthorizeSpending(
            n, abi.encodePacked(r, s, v, uint16(PQC_SIG.length), PQC_SIG, uint16(PQC_KEY.length), PQC_KEY)
        );
    }

    function test_NonceReplayIsRejected() public {
        _readyToSpend(1_000_000e18);
        uint256 used = dao.robotNonce() - 1;
        bytes32 h = _authHash(used);
        vm.warp(vm.getBlockTimestamp() + 61 days);
        bytes memory sig = _hybrid(h, PQC_SIG, PQC_KEY);
        vm.expectRevert(ObsCorralFarmDAO.BadNonce.selector);
        dao.robotAuthorizeSpending(used, sig);
    }

    function test_RobotActionsRequireSealedSystem() public {
        _setupRobot(); // configured but NOT sealed
        vm.warp(vm.getBlockTimestamp() + 61 days);
        uint256 n = dao.robotNonce();
        vm.expectRevert(ObsCorralFarmDAO.NotSealed.selector);
        dao.robotAuthorizeSpending(n, _hybrid(_authHash(n), PQC_SIG, PQC_KEY));
    }

    /*//////////////////// 2-month authorization cadence ////////////////////*/

    function test_AuthorizationOnlyOncePerTwoMonths() public {
        _seal();
        _authorize();

        vm.warp(vm.getBlockTimestamp() + 59 days);
        uint256 n = dao.robotNonce();
        bytes32 h = _authHash(n);
        _commit(h, PQC_SIG, PQC_KEY);
        vm.expectRevert(ObsCorralFarmDAO.AuthTooSoon.selector);
        dao.robotAuthorizeSpending(n, _hybrid(h, PQC_SIG, PQC_KEY));

        // nonce did not advance on the reverted call, so the commitment still stands
        vm.warp(vm.getBlockTimestamp() + 2 days); // now past 60 days
        dao.robotAuthorizeSpending(n, _hybrid(h, PQC_SIG, PQC_KEY));
        assertTrue(dao.authorizationActive());
    }

    function test_AuthorizationWindowExpiresAfterTwoMonths() public {
        _readyToSpend(1_000_000e18);
        assertTrue(dao.authorizationActive());
        vm.warp(vm.getBlockTimestamp() + 61 days);
        assertFalse(dao.authorizationActive(), "window closed until MCU re-approves");
    }

    /*//////////////////// project funding with timeouts ////////////////////*/

    function test_RobotCannotFundAFailedProposal() public {
        _join(alice);
        vm.prank(alice);
        uint256 id = dao.createProposal("p", ObsCorralFarmDAO.Category.Reef, payee, 1, 10, 10_000e18, 4, 7);
        vm.warp(vm.getBlockTimestamp() + 8 days);
        dao.finalizeProposal(id); // no votes -> failed

        _readyToSpend(1_000_000e18);
        uint256 n = dao.robotNonce();
        bytes32 h = keccak256(abi.encode(block.chainid, address(dao), "ACTIVATE", id, n));
        bytes memory sig = _sigFor(h);
        vm.expectRevert(ObsCorralFarmDAO.ProposalFailed.selector);
        dao.robotActivateProject(id, n, sig);
    }

    function test_MilestoneFundingIsMeteredAndTimedOut() public {
        uint256 id = _passedProposal(ObsCorralFarmDAO.Category.Reef, 1_000e18, 4);
        _readyToSpend(1_000_000e18);

        uint256 n = dao.robotNonce();
        bytes32 h = keccak256(abi.encode(block.chainid, address(dao), "ACTIVATE", id, n));
        uint256 pid = dao.robotActivateProject(id, n, _sigFor(h));

        // first tranche
        _milestone(pid, "m1");
        assertEq(obs.balanceOf(payee), 250e18, "1/4 released");

        // second tranche too early -> mathematically timed out
        uint256 n2 = dao.robotNonce();
        bytes32 h2 = keccak256(abi.encode(block.chainid, address(dao), "MILESTONE", pid, "m2", n2));
        _commit(h2, PQC_SIG, PQC_KEY);
        bytes memory sig2 = _hybrid(h2, PQC_SIG, PQC_KEY);
        vm.expectRevert(ObsCorralFarmDAO.TrancheTooSoon.selector);
        dao.robotCompleteMilestone(pid, "m2", n2, sig2);

        // after the 14-day timeout the same signature goes through
        vm.warp(vm.getBlockTimestamp() + 15 days);
        dao.robotCompleteMilestone(pid, "m2", n2, sig2);
        assertEq(obs.balanceOf(payee), 500e18, "2/4 released");

        vm.warp(vm.getBlockTimestamp() + 15 days);
        _milestone(pid, "m3");
        vm.warp(vm.getBlockTimestamp() + 15 days);
        _milestone(pid, "m4");

        assertEq(obs.balanceOf(payee), 1_000e18, "full budget only after every milestone");
        (,,, bool completed,,,,,) = dao.projects(pid);
        assertTrue(completed, "project marked complete");
    }

    function _milestone(uint256 pid, string memory ev) internal {
        uint256 n = dao.robotNonce();
        bytes32 h = keccak256(abi.encode(block.chainid, address(dao), "MILESTONE", pid, ev, n));
        _commit(h, PQC_SIG, PQC_KEY);
        dao.robotCompleteMilestone(pid, ev, n, _hybrid(h, PQC_SIG, PQC_KEY));
    }

    function test_CompletedProjectCannotBePaidAgain() public {
        uint256 id = _passedProposal(ObsCorralFarmDAO.Category.Reef, 100e18, 1);
        _readyToSpend(1_000_000e18);
        uint256 n = dao.robotNonce();
        bytes32 h = keccak256(abi.encode(block.chainid, address(dao), "ACTIVATE", id, n));
        uint256 pid = dao.robotActivateProject(id, n, _sigFor(h));
        _milestone(pid, "done");

        vm.warp(vm.getBlockTimestamp() + 15 days);
        uint256 n2 = dao.robotNonce();
        bytes32 h2 = keccak256(abi.encode(block.chainid, address(dao), "MILESTONE", pid, "again", n2));
        _commit(h2, PQC_SIG, PQC_KEY);
        vm.expectRevert(ObsCorralFarmDAO.ProjectDone.selector);
        dao.robotCompleteMilestone(pid, "again", n2, _hybrid(h2, PQC_SIG, PQC_KEY));
    }

    function test_SpendingBlockedBeforeBondingCurveGoal() public {
        uint256 id = _passedProposal(ObsCorralFarmDAO.Category.Reef, 100e18, 1);
        obs.mint(address(dao), 1_000_000e18);
        _seal();
        _authorize(); // authorized, but the 5B DAI goal was never reached

        uint256 n = dao.robotNonce();
        bytes32 h = keccak256(abi.encode(block.chainid, address(dao), "ACTIVATE", id, n));
        uint256 pid = dao.robotActivateProject(id, n, _sigFor(h));

        uint256 n2 = dao.robotNonce();
        bytes32 h2 = keccak256(abi.encode(block.chainid, address(dao), "MILESTONE", pid, "m", n2));
        _commit(h2, PQC_SIG, PQC_KEY);
        vm.expectRevert(ObsCorralFarmDAO.FundsLocked.selector);
        dao.robotCompleteMilestone(pid, "m", n2, _hybrid(h2, PQC_SIG, PQC_KEY));
    }

    function test_SpendingBlockedWhenAuthorizationWindowExpired() public {
        uint256 id = _passedProposal(ObsCorralFarmDAO.Category.Reef, 100e18, 1);
        _readyToSpend(1_000_000e18);
        uint256 n = dao.robotNonce();
        bytes32 h = keccak256(abi.encode(block.chainid, address(dao), "ACTIVATE", id, n));
        uint256 pid = dao.robotActivateProject(id, n, _sigFor(h));

        vm.warp(vm.getBlockTimestamp() + 61 days); // window lapsed
        uint256 n2 = dao.robotNonce();
        bytes32 h2 = keccak256(abi.encode(block.chainid, address(dao), "MILESTONE", pid, "m", n2));
        _commit(h2, PQC_SIG, PQC_KEY);
        vm.expectRevert(ObsCorralFarmDAO.AuthExpired.selector);
        dao.robotCompleteMilestone(pid, "m", n2, _hybrid(h2, PQC_SIG, PQC_KEY));
    }

    /// @dev Anti-dump: at most 2.5% of the vault may leave per 2-month window.
    function test_WindowCapPreventsPriceCrash() public {
        uint256 id = _passedProposal(ObsCorralFarmDAO.Category.Reef, 100_000e18, 1);
        _readyToSpend(1_000_000e18); // cap = 25,000 OBS
        assertEq(dao.windowCap(), 25_000e18);

        uint256 n = dao.robotNonce();
        bytes32 h = keccak256(abi.encode(block.chainid, address(dao), "ACTIVATE", id, n));
        uint256 pid = dao.robotActivateProject(id, n, _sigFor(h));

        uint256 n2 = dao.robotNonce();
        bytes32 h2 = keccak256(abi.encode(block.chainid, address(dao), "MILESTONE", pid, "big", n2));
        _commit(h2, PQC_SIG, PQC_KEY);
        vm.expectRevert(ObsCorralFarmDAO.WindowCapExceeded.selector);
        dao.robotCompleteMilestone(pid, "big", n2, _hybrid(h2, PQC_SIG, PQC_KEY));
    }

    /// @dev Coral IVF keeps a reserved slice that non-IVF work cannot touch.
    function test_CoralIVFReserveIsProtected() public {
        uint256 id = _passedProposal(ObsCorralFarmDAO.Category.Reef, 25_000e18, 1);
        _readyToSpend(1_000_000e18); // window cap fixed at 25,000 OBS

        uint256 n = dao.robotNonce();
        bytes32 h = keccak256(abi.encode(block.chainid, address(dao), "ACTIVATE", id, n));
        uint256 pid = dao.robotActivateProject(id, n, _sigFor(h));

        // Vault drains elsewhere; 15% of what remains is reserved for coral IVF.
        vm.prank(address(dao));
        obs.transfer(address(0xD1E), 972_000e18);
        assertEq(dao.vaultBalance(), 28_000e18);

        uint256 n2 = dao.robotNonce();
        bytes32 h2 = keccak256(abi.encode(block.chainid, address(dao), "MILESTONE", pid, "m", n2));
        _commit(h2, PQC_SIG, PQC_KEY);
        bytes memory sig2 = _hybrid(h2, PQC_SIG, PQC_KEY);
        // 28,000 - 25,000 = 3,000 which is under the 4,200 IVF floor
        vm.expectRevert(ObsCorralFarmDAO.IVFReserveBreach.selector);
        dao.robotCompleteMilestone(pid, "m", n2, sig2);
    }

    /*//////////////////// robot-enforced real-world logging ////////////////////*/

    function test_RobotAttestsScubaAfterSealing() public {
        _join(alice);
        _seal();
        uint256 n = dao.robotNonce();
        bytes32 h = keccak256(abi.encode(block.chainid, address(dao), "SCUBA", alice, n));
        dao.robotAttestScuba(alice, n, _sigFor(h));
        (,, bool certified,) = dao.members(alice);
        assertTrue(certified, "MCU-attested certification");
    }

    function test_DeploymentCannotExceedVotedHeadcount() public {
        uint256 id = _passedProposal(ObsCorralFarmDAO.Category.Reef, 0, 0); // headcount 100
        _seal();
        uint256 n = dao.robotNonce();
        bytes32 h = keccak256(abi.encode(block.chainid, address(dao), "DEPLOY", id, uint256(500), uint32(101), n));
        _commit(h, PQC_SIG, PQC_KEY);
        vm.expectRevert(ObsCorralFarmDAO.BadParams.selector);
        dao.robotRecordDeployment(id, 500, 101, n, _hybrid(h, PQC_SIG, PQC_KEY));
    }

    function test_RobotLogsCoralDeployment() public {
        uint256 id = _passedProposal(ObsCorralFarmDAO.Category.Reef, 0, 0);
        _seal();
        uint256 n = dao.robotNonce();
        bytes32 h = keccak256(abi.encode(block.chainid, address(dao), "DEPLOY", id, uint256(500), uint32(20), n));
        _commit(h, PQC_SIG, PQC_KEY);
        dao.robotRecordDeployment(id, 500, 20, n, _hybrid(h, PQC_SIG, PQC_KEY));
        assertEq(dao.totalFragmentsDeployed(), 500);
        assertEq(dao.deploymentCount(), 1);
    }

    /*//////////////////// audit-fix regressions ////////////////////*/

    /// @dev A passed budget must fund exactly one project, or the robot could
    ///      re-activate the same approved amount indefinitely.
    function test_ProposalCannotBeActivatedTwice() public {
        uint256 id = _passedProposal(ObsCorralFarmDAO.Category.Reef, 1_000e18, 2);
        _readyToSpend(1_000_000e18);

        uint256 n = dao.robotNonce();
        bytes32 h = keccak256(abi.encode(block.chainid, address(dao), "ACTIVATE", id, n));
        dao.robotActivateProject(id, n, _sigFor(h));

        uint256 n2 = dao.robotNonce();
        bytes32 h2 = keccak256(abi.encode(block.chainid, address(dao), "ACTIVATE", id, n2));
        bytes memory sig2 = _sigFor(h2);
        vm.expectRevert(ObsCorralFarmDAO.AlreadyActivated.selector);
        dao.robotActivateProject(id, n2, sig2);
        assertEq(dao.projectCount(), 1, "one proposal, one project");
    }

    /// @dev The robot pays the address the DAO voted for; it cannot choose one.
    function test_RobotCannotRedirectFundsFromVotedPayee() public {
        uint256 id = _passedProposal(ObsCorralFarmDAO.Category.Reef, 1_000e18, 2);
        _readyToSpend(1_000_000e18);

        uint256 n = dao.robotNonce();
        bytes32 h = keccak256(abi.encode(block.chainid, address(dao), "ACTIVATE", id, n));
        uint256 pid = dao.robotActivateProject(id, n, _sigFor(h));

        (, address projectPayee,,,,,,,) = dao.projects(pid);
        (, address votedPayee,,,,,,,,,,,,) = dao.proposals(id);
        assertEq(projectPayee, votedPayee, "payee comes from the vote, not the robot");
        assertEq(projectPayee, payee);
    }

    /// @dev OBS is a third-party token. A USDT-style no-return transfer must work.
    function test_NonStandardERC20WithNoReturnValueIsAccepted() public {
        MockOBSNoReturn nr = new MockOBSNoReturn();
        vm.etch(OBS_ADDR, address(nr).code);
        MockOBSNoReturn t = MockOBSNoReturn(OBS_ADDR);

        t.mint(alice, 1_000e18);
        vm.prank(alice);
        t.approve(address(dao), 1_000e18);
        vm.prank(alice);
        dao.depositObsToVault(1_000e18);
        assertEq(dao.vaultBalance(), 1_000e18, "no-return transferFrom accepted");
    }

    /// @dev A call into a codeless address returns success with empty data. That
    ///      must not be mistaken for a completed token transfer.
    function test_CodelessTokenRevertsInsteadOfSilentlySucceeding() public {
        vm.etch(OBS_ADDR, hex"");
        vm.prank(alice);
        vm.expectRevert(ObsCorralFarmDAO.TransferFailed.selector);
        dao.depositObsToVault(1e18);
    }

    /// @dev State is committed before the external transfer, and the guard blocks
    ///      a token that calls back in.
    function test_ReentrantTokenCannotDoubleSpend() public {
        ReentrantOBS re = new ReentrantOBS();
        vm.etch(OBS_ADDR, address(re).code);
        ReentrantOBS t = ReentrantOBS(OBS_ADDR);
        t.setDao(address(dao));

        uint256 id = _passedProposal(ObsCorralFarmDAO.Category.Reef, 1_000e18, 2);
        t.mint(address(dao), 1_000_000e18);
        t.setRaised(dao.FUNDING_GOAL_DAI());
        dao.checkAndUnlockFunds();
        _seal();
        _authorize();

        uint256 n = dao.robotNonce();
        bytes32 h = keccak256(abi.encode(block.chainid, address(dao), "ACTIVATE", id, n));
        uint256 pid = dao.robotActivateProject(id, n, _sigFor(h));
        _milestone(pid, "m1");

        assertTrue(t.tripped(), "token did attempt to re-enter");
        assertTrue(t.reentryReverted(), "re-entry was rejected");
        (,,,,, uint8 done,,, uint256 released) = dao.projects(pid);
        assertEq(done, 1, "exactly one milestone recorded");
        assertEq(released, 500e18, "exactly one tranche released");
    }

    /*//////////////////// fuzz ////////////////////*/

    /// @dev A member can never cast more votes than the LP they were granted.
    function testFuzz_VotesNeverExceedMonthlyGrant(uint256 a, uint256 b) public {
        a = bound(a, 1, 50e18);
        b = bound(b, 1, 50e18);
        _join(alice);
        uint256 id = _openProposal(alice); // costs 50 LP, leaves 50

        vm.startPrank(alice);
        dao.vote(id, true, a);
        if (a + b > 50e18) {
            vm.expectRevert(ObsCorralFarmDAO.InsufficientLP.selector);
            dao.vote(id, true, b);
        } else {
            dao.vote(id, true, b);
        }
        vm.stopPrank();

        assertLe(dao.stakedOn(id, alice), 50e18, "cannot vote more LP than held");
        assertLe(dao.stakedOn(id, alice) + dao.votingPower(alice), 50e18);
    }

    /// @dev Tranches must sum to exactly the voted budget: no dust left behind,
    ///      and never a wei more than the DAO approved.
    function testFuzz_MilestoneTranchesSumToBudget(uint256 budget, uint8 milestones) public {
        budget = bound(budget, 1e18, 20_000e18);
        milestones = uint8(bound(milestones, 1, 24));

        uint256 id = _passedProposal(ObsCorralFarmDAO.Category.Reef, budget, milestones);
        _readyToSpend(10_000_000e18); // window cap 250,000 OBS covers any budget above

        uint256 n = dao.robotNonce();
        bytes32 h = keccak256(abi.encode(block.chainid, address(dao), "ACTIVATE", id, n));
        uint256 pid = dao.robotActivateProject(id, n, _sigFor(h));

        for (uint256 i; i < milestones; ++i) {
            vm.warp(vm.getBlockTimestamp() + 15 days);
            if (!dao.authorizationActive()) _authorize();
            _milestone(pid, "m");
        }

        (,,, bool completed,,,,, uint256 released) = dao.projects(pid);
        assertTrue(completed, "completed only after every milestone");
        assertEq(released, budget, "tranches sum to exactly the voted budget");
        assertEq(obs.balanceOf(payee), budget, "payee received exactly the budget");
    }
}
