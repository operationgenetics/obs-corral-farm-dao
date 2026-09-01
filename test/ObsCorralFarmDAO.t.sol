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

contract MockPQCVerifier is IPQCVerifier {
    bool public shouldVerify = true;

    function setShouldVerify(bool _shouldVerify) external { shouldVerify = _shouldVerify; }

    function verify(
        bytes32,
        bytes calldata,
        bytes calldata
    ) external view override returns (bool) {
        return shouldVerify;
    }
}

contract ObsCorralFarmDAOTest is Test {
    ObsCorralFarmDAO dao;
    MockBindingCurve bindingCurve;
    MockERC20Vault vaultToken;
    MockPQCVerifier pqcVerifier;

    address constant OBS_TOKEN_ADDR = 0x2D8760e2877148d239a54952A458710553B2B54b;
    address masterController = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    address roomieBot = address(0x888);

    uint256 masterControllerPrivateKey = 0xA11CE;
    uint256 roomieBotPrivateKey = 0xB0B;

    bytes initialDaoEcdsaPubKey;
    bytes initialDaoPqcKey = hex"feedfacefeedface";

    function setUp() public {
        vaultToken = new MockERC20Vault();
        bindingCurve = new MockBindingCurve();
        pqcVerifier = new MockPQCVerifier();

        vm.etch(OBS_TOKEN_ADDR, address(bindingCurve).code);
        bindingCurve = MockBindingCurve(OBS_TOKEN_ADDR);

        (address masterAddr, bytes memory masterPubKey) = _deriveKeyPair(masterControllerPrivateKey);
        initialDaoEcdsaPubKey = masterPubKey;

        dao = new ObsCorralFarmDAO(
            address(vaultToken),
            initialDaoEcdsaPubKey,
            initialDaoPqcKey
        );
    }

    function _deriveKeyPair(uint256 privateKey) internal pure returns (address, bytes memory) {
        bytes32 privKeyBytes = bytes32(privateKey);

        address addr = address(uint160(uint256(keccak256(abi.encodePacked(privKeyBytes)))));
        bytes memory pubKey = abi.encodePacked(uint256(1), uint256(1));
        return (addr, pubKey);
    }

    function _signMessage(uint256 privateKey, bytes32 messageHash) internal pure returns (uint8 v, bytes32 r, bytes32 s) {
        (v, r, s) = vm.sign(privateKey, messageHash);
    }

    function _buildHybridSignature(
        uint256 privateKey,
        bytes32 messageHash,
        bytes memory pqcSig,
        bytes memory pqcPubKey
    ) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, messageHash);

        bytes memory ecdsaSig = abi.encodePacked(r, s, v);

        if (pqcSig.length == 0 && pqcPubKey.length == 0) {
            return ecdsaSig;
        }

        bytes memory pqcLenBytes = abi.encodePacked(uint16(pqcSig.length));
        bytes memory combined = abi.encodePacked(ecdsaSig, pqcLenBytes, pqcSig);

        if (pqcPubKey.length > 0) {
            bytes memory pqcPubKeyLenBytes = abi.encodePacked(uint16(pqcPubKey.length));
            combined = abi.encodePacked(combined, pqcPubKeyLenBytes, pqcPubKey);
        }

        return combined;
    }

    function _buildRobotHybridSig(
        address sender,
        address recipient,
        uint256 amount,
        uint256 nonce,
        string memory missionLog,
        bytes memory pqcSig,
        bytes memory pqcPubKey
    ) internal view returns (bytes memory) {
        bytes32 msgHash = keccak256(abi.encode(sender, recipient, amount, nonce, missionLog));
        bytes32 ethSignedHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", msgHash));
        return _buildHybridSignature(roomieBotPrivateKey, ethSignedHash, pqcSig, pqcPubKey);
    }

    function _buildDeploymentHybridSig(
        address sender,
        uint256 fragments,
        uint256 headcount,
        string memory sectorTag,
        uint256 nonce,
        bytes memory pqcSig,
        bytes memory pqcPubKey
    ) internal view returns (bytes memory) {
        bytes32 msgHash = keccak256(abi.encode(sender, fragments, headcount, sectorTag, nonce));
        bytes32 ethSignedHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", msgHash));
        return _buildHybridSignature(roomieBotPrivateKey, ethSignedHash, pqcSig, pqcPubKey);
    }

    function _buildTargetHybridSig(
        address sender,
        uint256 measuredIndex,
        uint256 nonce,
        bytes memory pqcSig,
        bytes memory pqcPubKey
    ) internal view returns (bytes memory) {
        bytes32 msgHash = keccak256(abi.encode(sender, measuredIndex, nonce));
        bytes32 ethSignedHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", msgHash));
        return _buildHybridSignature(roomieBotPrivateKey, ethSignedHash, pqcSig, pqcPubKey);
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

    function test_MasterControllerIsAuthorizedSigner() public view {
        assertTrue(dao.isAuthorizedSigner(masterController));
        assertTrue(dao.isSignerAuthorized(masterController));
        assertEq(dao.getSignerPQCKeyCount(masterController), 1);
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
        bytes memory robotEcdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes memory robotPqcKey = hex"deadbeefdeadbeef";

        vm.prank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, robotEcdsaKey, robotPqcKey);

        assertEq(dao.connectedRoomieRobotAddress(), roomieBot);
        assertTrue(dao.systemPermanentlyLocked());
        assertTrue(dao.isAuthorizedSigner(roomieBot));
        assertEq(dao.getSignerPQCKeyCount(roomieBot), 1);
    }

    function test_RobotConfigUpdateRevocation() public {
        bytes memory robotEcdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes memory robotPqcKey = hex"deadbeefdeadbeef";

        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, robotEcdsaKey, robotPqcKey);
        dao.revokeRobotConfigUpdates();
        vm.stopPrank();

        assertFalse(dao.robotConfigUpdatable());

        vm.prank(masterController);
        vm.expectRevert("Robot configuration updates permanently locked");
        dao.setupRoomieRobotAndLock(address(0x999), robotEcdsaKey, hex"aabb");
    }

    function test_MakeContractImmutable() public {
        bytes memory robotEcdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes memory robotPqcKey = hex"deadbeefdeadbeef";

        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, robotEcdsaKey, robotPqcKey);
        dao.makeContractImmutable();
        vm.stopPrank();

        assertFalse(dao.robotConfigUpdatable());
        assertTrue(dao.systemPermanentlyLocked());

        vm.prank(masterController);
        vm.expectRevert("Robot configuration updates permanently locked");
        dao.setupRoomieRobotAndLock(address(0x999), robotEcdsaKey, hex"aabb");
    }

    function test_Robot2MonthAuthorizationTimeout() public {
        bytes memory robotEcdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes memory robotPqcKey = hex"deadbeefdeadbeef";

        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, robotEcdsaKey, robotPqcKey);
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
        bytes memory robotEcdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes memory robotPqcKey = hex"deadbeefdeadbeef";

        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, robotEcdsaKey, robotPqcKey);
        vm.stopPrank();

        bytes memory hybridSig = _buildRobotHybridSig(
            roomieBot, address(0x111), 100 ether, 0, "test", hex"", hex""
        );

        vm.prank(roomieBot);
        vm.expectRevert("Vault funds not unlocked via bonding curve");
        dao.executeRobotOperationsWithPQC(address(0x111), 100 ether, 0, "test", hybridSig);
    }

    function test_RobotOperationsRequireSystemLocked() public {
        bytes memory robotEcdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes memory robotPqcKey = hex"deadbeefdeadbeef";

        bindingCurve.setRaisedDAI(5_000_000_000 * 10**18);
        dao.checkAndUnlockFunds();

        bytes memory hybridSig = _buildRobotHybridSig(
            roomieBot, address(0x111), 100 ether, 0, "test", hex"", hex""
        );

        vm.prank(roomieBot);
        vm.expectRevert("System not locked");
        dao.executeRobotOperationsWithPQC(address(0x111), 100 ether, 0, "test", hybridSig);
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
        bytes memory robotEcdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes memory robotPqcKey = hex"deadbeefdeadbeef";

        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, robotEcdsaKey, robotPqcKey);
        vm.stopPrank();

        assertEq(dao.deploymentCount(), 0);
        assertEq(dao.totalCoralFragmentsDeployed(), 0);
    }

    function test_CorralTargetEnforcement() public {
        bytes memory robotEcdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes memory robotPqcKey = hex"deadbeefdeadbeef";

        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, robotEcdsaKey, robotPqcKey);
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

    // --- Hybrid PQC Security Tests ---

    function test_PQCVerifierSetup() public {
        vm.prank(masterController);
        dao.setPQCVerifier(address(pqcVerifier));

        assertEq(address(dao.pqcVerifier()), address(pqcVerifier));
    }

    function test_PQCVerifierLocked() public {
        vm.startPrank(masterController);
        dao.setPQCVerifier(address(pqcVerifier));
        dao.lockPQCVerifierUpdates();
        vm.stopPrank();

        vm.prank(masterController);
        vm.expectRevert("PQC verifier permanently locked");
        dao.setPQCVerifier(address(0x999));
    }

    function test_SignerRegistration() public {
        address signer = address(0x777);
        bytes memory ecdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes[] memory pqcKeys = new bytes[](1);
        pqcKeys[0] = hex"aabbccdd";

        vm.prank(masterController);
        dao.registerSigner(signer, ecdsaKey, pqcKeys);

        assertTrue(dao.isAuthorizedSigner(signer));
        assertEq(dao.getSignerPQCKeyCount(signer), 1);
    }

    function test_SignerRegistrationRequiresMasterController() public {
        address signer = address(0x777);
        bytes memory ecdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes[] memory pqcKeys = new bytes[](1);
        pqcKeys[0] = hex"aabbccdd";

        vm.prank(address(0x777));
        vm.expectRevert("Unauthorized: Master Controller only");
        dao.registerSigner(signer, ecdsaKey, pqcKeys);
    }

    function test_AddPQCKeyToSigner() public {
        address signer = address(0x777);
        bytes memory ecdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes[] memory pqcKeys = new bytes[](1);
        pqcKeys[0] = hex"aabbccdd";

        vm.startPrank(masterController);
        dao.registerSigner(signer, ecdsaKey, pqcKeys);

        bytes memory newPqcKey = hex"eeff0011";
        dao.addPQCKeyToSigner(signer, newPqcKey);
        vm.stopPrank();

        assertEq(dao.getSignerPQCKeyCount(signer), 2);
    }

    function test_RevokePQCKey() public {
        address signer = address(0x777);
        bytes memory ecdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes[] memory pqcKeys = new bytes[](1);
        pqcKeys[0] = hex"aabbccdd";

        vm.startPrank(masterController);
        dao.registerSigner(signer, ecdsaKey, pqcKeys);
        dao.revokePQCKey(signer, 0);
        vm.stopPrank();

        (, , , bool active) = dao.getSignerPQCKey(signer, 0);
        assertFalse(active);
    }

    function test_RevokeSigner() public {
        address signer = address(0x777);
        bytes memory ecdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes[] memory pqcKeys = new bytes[](1);
        pqcKeys[0] = hex"aabbccdd";

        vm.startPrank(masterController);
        dao.registerSigner(signer, ecdsaKey, pqcKeys);
        dao.revokeSigner(signer);
        vm.stopPrank();

        assertFalse(dao.isAuthorizedSigner(signer));
    }

    function test_PQCSignatureCommitment() public {
        bytes32 commitment = keccak256(abi.encodePacked("test_pqc_signature_commitment"));

        vm.prank(masterController);
        dao.commitPQCSignature(commitment, masterController);

        (bytes32 storedCommitment, uint256 timestamp, bool used) = dao.getPQCSignatureCommitment(commitment);
        assertEq(storedCommitment, commitment);
        assertTrue(used);
        assertGt(timestamp, 0);
    }

    function test_CannotReuseCommitment() public {
        bytes32 commitment = keccak256(abi.encodePacked("test_reuse"));

        vm.startPrank(masterController);
        dao.commitPQCSignature(commitment, masterController);
        vm.expectRevert("Commitment already used");
        dao.commitPQCSignature(commitment, masterController);
        vm.stopPrank();
    }

    function test_HybridSignatureVerificationECDSAOnly() public {
        bytes32 testHash = keccak256(abi.encodePacked("test_data"));
        bytes32 ethSignedHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", testHash));

        bytes memory hybridSig = _buildHybridSignature(
            masterControllerPrivateKey,
            ethSignedHash,
            hex"",
            hex""
        );

        assertTrue(dao.verifyHybridSignature(ethSignedHash, hybridSig));
    }

    function test_HybridSignatureVerificationWithPQCKey() public {
        address signer = address(0x777);
        uint256 signerPrivateKey = 0x777;
        bytes memory ecdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes memory pqcKey = hex"aabbccdd";
        bytes[] memory pqcKeys = new bytes[](1);
        pqcKeys[0] = pqcKey;

        vm.startPrank(masterController);
        dao.registerSigner(signer, ecdsaKey, pqcKeys);
        vm.stopPrank();

        bytes32 testHash = keccak256(abi.encodePacked("test_data"));
        bytes32 ethSignedHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", testHash));

        bytes memory hybridSig = _buildHybridSignature(
            signerPrivateKey,
            ethSignedHash,
            hex"7071635f7369676e61747572655f64617461",
            pqcKey
        );

        vm.prank(signer);
        assertTrue(dao.verifyHybridSignature(ethSignedHash, hybridSig));
    }

    function test_HybridRobotOperationsWithECDSA() public {
        bytes memory robotEcdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes memory robotPqcKey = hex"deadbeefdeadbeef";

        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, robotEcdsaKey, robotPqcKey);
        dao.lockPQCVerifierUpdates();
        vm.stopPrank();

        bindingCurve.setRaisedDAI(5_000_000_000 * 10**18);
        dao.checkAndUnlockFunds();

        bytes memory hybridSig = _buildRobotHybridSig(
            roomieBot, address(0x111), 100 ether, 0, "mission_log", hex"", hex""
        );

        vm.prank(roomieBot);
        dao.executeRobotOperationsWithPQC(address(0x111), 100 ether, 0, "mission_log", hybridSig);

        assertEq(dao.robotExecutionNonce(), 1);
        assertEq(vaultToken.balanceOf(address(0x111)), 100 ether);
    }

    function test_HybridDeploymentOperation() public {
        bytes memory robotEcdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes memory robotPqcKey = hex"deadbeefdeadbeef";

        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, robotEcdsaKey, robotPqcKey);
        vm.stopPrank();

        bytes memory hybridSig = _buildDeploymentHybridSig(
            roomieBot, 500, 10, "Pacific_Sector_7", 0, hex"", hex""
        );

        vm.prank(roomieBot);
        dao.recordCorralDeploymentWithPQC(500, 10, "Pacific_Sector_7", 0, hybridSig);

        assertEq(dao.robotExecutionNonce(), 1);
        assertEq(dao.deploymentCount(), 1);
        assertEq(dao.totalCoralFragmentsDeployed(), 500);
    }

    function test_HybridTargetReportOperation() public {
        bytes memory robotEcdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes memory robotPqcKey = hex"deadbeefdeadbeef";

        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, robotEcdsaKey, robotPqcKey);
        vm.stopPrank();

        bytes memory hybridSig = _buildTargetHybridSig(
            roomieBot, 50000 * 1e18, 0, hex"", hex""
        );

        vm.prank(roomieBot);
        dao.reportAndEnforceCorralTarget(50000 * 1e18, 0, hybridSig);

        assertEq(dao.verifiedCurrentCorralIndex(), 50000 * 1e18);
        assertFalse(dao.corralTargetReached());
    }

    function test_CorralTargetReachedTriggersLock() public {
        bytes memory robotEcdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes memory robotPqcKey = hex"deadbeefdeadbeef";

        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, robotEcdsaKey, robotPqcKey);
        vm.stopPrank();

        bytes memory hybridSig = _buildTargetHybridSig(
            roomieBot, 100000 * 1e18, 0, hex"", hex""
        );

        vm.prank(roomieBot);
        dao.reportAndEnforceCorralTarget(100000 * 1e18, 0, hybridSig);

        assertTrue(dao.corralTargetReached());
        assertEq(dao.verifiedCurrentCorralIndex(), 100000 * 1e18);
    }

    function test_NonceReplayProtection() public {
        bytes memory robotEcdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes memory robotPqcKey = hex"deadbeefdeadbeef";

        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, robotEcdsaKey, robotPqcKey);
        vm.stopPrank();

        bytes memory hybridSig = _buildDeploymentHybridSig(
            roomieBot, 500, 10, "sector", 0, hex"", hex""
        );

        vm.prank(roomieBot);
        dao.recordCorralDeploymentWithPQC(500, 10, "sector", 0, hybridSig);

        bytes memory replaySig = _buildDeploymentHybridSig(
            roomieBot, 500, 10, "sector", 0, hex"", hex""
        );

        vm.prank(roomieBot);
        vm.expectRevert("Invalid nonce");
        dao.recordCorralDeploymentWithPQC(500, 10, "sector", 0, replaySig);
    }

    function test_EmergencyRecovery() public {
        address recoveryWallet = address(0x666);

        vm.startPrank(masterController);
        dao.setEmergencyRecoveryWallet(recoveryWallet);
        dao.activateEmergencyRecovery();
        vm.stopPrank();

        assertTrue(dao.emergencyRecoveryActive());

        address signer = address(0x777);
        bytes memory ecdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes[] memory pqcKeys = new bytes[](1);
        pqcKeys[0] = hex"aabbccdd";

        vm.prank(masterController);
        dao.registerSigner(signer, ecdsaKey, pqcKeys);

        bytes memory newPqcKey = hex"eeff00112233";
        vm.prank(recoveryWallet);
        dao.emergencyRotatePQCKey(signer, newPqcKey);

        assertEq(dao.getSignerPQCKeyCount(signer), 2);
    }

    function test_EmergencyRecoveryRequiresActivation() public {
        address signer = address(0x777);
        bytes memory ecdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes[] memory pqcKeys = new bytes[](1);
        pqcKeys[0] = hex"aabbccdd";

        vm.prank(masterController);
        dao.registerSigner(signer, ecdsaKey, pqcKeys);

        bytes memory newPqcKey = hex"eeff00112233";
        vm.prank(masterController);
        vm.expectRevert("Emergency recovery not active");
        dao.emergencyRotatePQCKey(signer, newPqcKey);
    }

    function test_SignerNonceTracking() public {
        address signer = address(0x777);
        uint256 signerPrivateKey = 0x777;
        bytes memory ecdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes[] memory pqcKeys = new bytes[](1);
        pqcKeys[0] = hex"aabbccdd";

        vm.startPrank(masterController);
        dao.registerSigner(signer, ecdsaKey, pqcKeys);
        vm.stopPrank();

        bytes memory robotEcdsaKey = hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001";
        bytes memory robotPqcKey = hex"deadbeefdeadbeef";

        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(signer, ecdsaKey, robotPqcKey);
        vm.stopPrank();

        assertEq(dao.getSignerNonce(signer), 0);

        bindingCurve.setRaisedDAI(5_000_000_000 * 10**18);
        dao.checkAndUnlockFunds();

        bytes memory hybridSig = _buildRobotHybridSig(
            signer, address(0x111), 50 ether, 0, "test", hex"", hex""
        );

        vm.prank(signer);
        dao.executeRobotOperationsWithPQC(address(0x111), 50 ether, 0, "test", hybridSig);

        assertEq(dao.getSignerNonce(signer), 1);
    }
}
