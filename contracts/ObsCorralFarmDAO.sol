// SPDX-License-Identifier: AGPLv3-3.0
pragma solidity ^0.8.24;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

interface IBindingCurveToken {
    function totalRaisedDAI() external view returns (uint256);
}

interface IERC20 {
    function transfer(address recipient, uint256 amount) external returns (bool);
    function transferFrom(address sender, address recipient, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
}

interface IPQCVerifier {
    function verify(
        bytes32 messageHash,
        bytes calldata signature,
        bytes calldata publicKey
    ) external view returns (bool);
}

contract ObsCorralFarmDAO {

    struct Member {
        bool joined;
        bool active;
        bool scubaCertified;
        uint256 lastClaimMonth;
        uint256 joinTimestamp;
    }

    struct Proposal {
        uint256 id;
        address proposer;
        string description;
        uint256 targetLocationIndex;
        uint256 assignedHeadcount;
        uint256 allocatedBudgetDAI;
        uint256 forVotes;
        uint256 againstVotes;
        uint256 deadline;
        uint256 costPaid;
        bool executed;
        address[] votersList;
    }

    struct CorralLogisticsLog {
        uint256 deploymentId;
        uint256 coralFragmentsCount;
        uint256 assignedHeadcount;
        uint256 timestamp;
        string coastalSectorTag;
        bool distributedForEcologicalUseOnly;
    }

    struct PQCKeyRegistration {
        bytes publicKey;
        bytes32 boundEcdsaKeyHash;
        uint256 registeredAt;
        bool active;
    }

    address public constant MASTER_CONTROLLER_WALLET = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    address public constant OBS_TOKEN_ADDRESS = 0x2D8760e2877148d239a54952A458710553B2B54b;

    IBindingCurveToken public immutable obsToken;
    IERC20 public immutable obsVaultToken;

    string public constant DAO_MISSION = unicode"ObsCorral Farm DAO operates the largest coral facility on earth out of Tucson, Arizona. Autonomous Tesla semis load temperature-controlled coral fragments and AI-formulated, quantum-tested eco-friendly underwater glue ('Pegalo') for distribution to coastlines nationwide. Smaller off-grid regional facilities are deployed as needed. Members propose optimal scuba deployment locations, headcounts, and paid member ocean trips to prevent congestion. Larval seeding (coral IVF) is funded directly from treasury milestones after hitting 5 billion DAI. Members cannot be kicked; they may only burn their membership to open slots. All members must be scuba certified before their first dive.";

    uint256 public constant FUNDING_GOAL_DAI = 5_000_000_000 * 10**18;
    uint256 public constant MONTHLY_LP_GRANT = 100 * 10**18;
    uint256 public constant PROPOSAL_COST = 50 * 10**18;
    uint256 public constant MAX_MEMBERS = 20_000;
    uint256 public constant CORRAL_TARGET_INDEX = 100000 * 10**18;

    string public constant ipfsLogoCID = "bafybeibwefcd3zidp4echnjpjd4xtepif7fivxpp3dsvtlxvxoum5z7jqu";

    mapping(address => Member) public members;
    address[] public memberList;
    uint256 public activeMemberCount;

    mapping(address => mapping(uint256 => uint256)) public monthlyLPBal;
    mapping(address => mapping(uint256 => bool)) public monthlyClaimed;

    uint256 public proposalCount;
    mapping(uint256 => Proposal) public proposals;
    mapping(uint256 => mapping(address => bool)) public hasVotedOnProposal;

    bool public fundsUnlocked;
    address public connectedRoomieRobotAddress;

    bool public robotConfigUpdatable = true;
    bool public systemPermanentlyLocked = false;
    uint256 public robotExecutionNonce;
    uint256 public daoGovernanceNonce;

    bool public corralTargetReached = false;
    uint256 public verifiedCurrentCorralIndex;

    uint256 public deploymentCount;
    mapping(uint256 => CorralLogisticsLog) public corralDeployments;
    uint256 public totalCoralFragmentsDeployed;

    bool public coralIvFUnlocked = false;

    uint256 public lastRobotAuthorizationTimestamp;
    uint256 public constant ROBOT_AUTH_INTERVAL = 60 days;

    // --- Hybrid PQC Security State ---

    IPQCVerifier public pqcVerifier;
    bool public pqcVerifierUpdatable = true;

    mapping(address => PQCKeyRegistration[]) public signerPQCKeys;
    mapping(address => bytes32) public signerEcdsaPubKeyHash;
    mapping(address => uint256) public signerPQCKeyCount;
    mapping(address => bool) public isAuthorizedSigner;

    mapping(bytes32 => bytes32) public pqcSignatureCommitments;
    mapping(bytes32 => uint256) public commitmentTimestamps;
    mapping(bytes32 => bool) public commitmentUsed;

    mapping(address => uint256) public signerNonces;

    address public emergencyRecoveryWallet;
    bool public emergencyRecoveryActive;

    // --- Events ---

    event MemberJoined(address indexed member, uint256 timestamp);
    event MemberBurned(address indexed member, uint256 timestamp);
    event ScubaCertificationVerified(address indexed member, uint256 timestamp);
    event LPtokensIssued(address indexed member, uint256 month, uint256 amount);
    event ProposalCreated(uint256 indexed proposalId, address indexed proposer, string description, uint256 headcount, uint256 budget, uint256 deadline);
    event Voted(uint256 indexed proposalId, address indexed voter, bool support, uint256 weight);
    event FundsUnlocked(uint256 totalRaisedDAI);
    event RoomieRobotLinkedAndLocked(address indexed masterWallet, address indexed roomieRobot, bytes pqcPublicKey);
    event RobotConfigUpdatesRevoked(address indexed masterWallet, uint256 timestamp);
    event ContractMadeImmutable(address indexed masterWallet, uint256 timestamp);
    event FundsDisbursedByRobot(address indexed recipient, uint256 amount, string missionLog, uint256 nonce);
    event CorralLogisticsLoggedByRobot(uint256 indexed deploymentId, uint256 fragments, uint256 headcount, string sectorTag, uint256 timestamp);
    event CoralIvFUnlocked(uint256 timestamp, string notice);
    event CorralTargetReached(uint256 verifiedIndex, string finalNotice);
    event RobotFundsAuthorized(address indexed robot, uint256 timestamp);
    event ObsDepositedToVault(address indexed sender, uint256 amount);

    event HybridPQCSignatureVerified(address indexed signer, bytes32 messageHash, bytes32 pqcCommitment, bool pqcVerified);
    event PQCKeyRegistered(address indexed signer, uint256 keyIndex, bytes32 pqcKeyHash, bytes32 boundEcdsaKeyHash);
    event PQCKeyRevoked(address indexed signer, uint256 keyIndex, bytes32 pqcKeyHash);
    event PQCSignatureCommitted(bytes32 indexed commitmentHash, address indexed signer, uint256 timestamp);
    event PQCSignatureVerifiedOnChain(bytes32 indexed messageHash, address indexed signer, bool result);
    event PQCSignatureVerifiedViaVerifier(bytes32 indexed messageHash, address indexed signer, address verifier, bool result);
    event PQCVerifierUpdated(address indexed oldVerifier, address indexed newVerifier);
    event SignerRegistered(address indexed signer, bytes32 ecdsaKeyHash, uint256 pqcKeyCount);
    event SignerRevoked(address indexed signer);
    event EmergencyRecoveryActivated(address indexed wallet, uint256 timestamp);
    event HybridSignatureVerificationFailed(address indexed signer, bytes32 messageHash, string reason);

    modifier onlyMasterController() {
        require(msg.sender == MASTER_CONTROLLER_WALLET, "Unauthorized: Master Controller only");
        _;
    }

    modifier onlyAuthorizedSigner() {
        require(isAuthorizedSigner[msg.sender], "Unauthorized: Not an authorized signer");
        _;
    }

    constructor(
        address _obsVaultTokenAddress,
        bytes memory _initialDaoEcdsaPubKey,
        bytes memory _initialDaoPqcKey
    ) {
        obsToken = IBindingCurveToken(OBS_TOKEN_ADDRESS);
        obsVaultToken = IERC20(_obsVaultTokenAddress);
        lastRobotAuthorizationTimestamp = block.timestamp;

        members[MASTER_CONTROLLER_WALLET] = Member({
            joined: true,
            active: true,
            scubaCertified: true,
            lastClaimMonth: _getCurrentMonth(),
            joinTimestamp: block.timestamp
        });
        memberList.push(MASTER_CONTROLLER_WALLET);
        activeMemberCount++;
        _claimMonthlyLP(MASTER_CONTROLLER_WALLET);

        _registerSignerKeysSingle(
            MASTER_CONTROLLER_WALLET,
            _initialDaoEcdsaPubKey,
            _initialDaoPqcKey
        );
    }

    // --- PQC Verifier Management ---

    function setPQCVerifier(address _verifier) external onlyMasterController {
        require(pqcVerifierUpdatable, "PQC verifier permanently locked");
        require(_verifier != address(0), "Invalid verifier address");
        address oldVerifier = address(pqcVerifier);
        pqcVerifier = IPQCVerifier(_verifier);
        emit PQCVerifierUpdated(oldVerifier, _verifier);
    }

    function lockPQCVerifierUpdates() external onlyMasterController {
        require(pqcVerifierUpdatable, "Already locked");
        pqcVerifierUpdatable = false;
    }

    // --- Hybrid Signer Registration ---

    function registerSigner(
        address signer,
        bytes calldata ecdsaPubKey,
        bytes[] calldata pqcPubKeys
    ) external onlyMasterController {
        require(!isAuthorizedSigner[signer], "Signer already registered");
        require(ecdsaPubKey.length == 64, "Invalid ECDSA public key length");
        require(pqcPubKeys.length > 0, "At least one PQC key required");
        for (uint256 i = 0; i < pqcPubKeys.length; i++) {
            require(pqcPubKeys[i].length > 0, "Empty PQC key");
        }

        _registerSignerKeysMulti(signer, ecdsaPubKey, pqcPubKeys);
    }

    function _registerSignerKeysSingle(
        address signer,
        bytes memory ecdsaPubKey,
        bytes memory pqcPubKey
    ) internal {
        bytes32 ecdsaHash = keccak256(ecdsaPubKey);
        signerEcdsaPubKeyHash[signer] = ecdsaHash;
        isAuthorizedSigner[signer] = true;

        _addPQCKey(signer, pqcPubKey, ecdsaHash);

        emit SignerRegistered(signer, ecdsaHash, signerPQCKeyCount[signer]);
    }

    function _registerSignerKeysMulti(
        address signer,
        bytes memory ecdsaPubKey,
        bytes[] memory pqcPubKeys
    ) internal {
        bytes32 ecdsaHash = keccak256(ecdsaPubKey);
        signerEcdsaPubKeyHash[signer] = ecdsaHash;
        isAuthorizedSigner[signer] = true;

        for (uint256 i = 0; i < pqcPubKeys.length; i++) {
            _addPQCKey(signer, pqcPubKeys[i], ecdsaHash);
        }

        emit SignerRegistered(signer, ecdsaHash, signerPQCKeyCount[signer]);
    }

    function _addPQCKey(
        address signer,
        bytes memory pqcPubKey,
        bytes32 ecdsaHash
    ) internal {
        uint256 keyIndex = signerPQCKeyCount[signer];
        bytes32 pqcKeyHash = keccak256(pqcPubKey);

        signerPQCKeys[signer].push(PQCKeyRegistration({
            publicKey: pqcPubKey,
            boundEcdsaKeyHash: ecdsaHash,
            registeredAt: block.timestamp,
            active: true
        }));

        signerPQCKeyCount[signer] = keyIndex + 1;
        emit PQCKeyRegistered(signer, keyIndex, pqcKeyHash, ecdsaHash);
    }

    function addPQCKeyToSigner(
        address signer,
        bytes calldata pqcPubKey
    ) external onlyMasterController {
        require(isAuthorizedSigner[signer], "Signer not registered");
        require(pqcPubKey.length > 0, "Empty PQC key");
        require(signerPQCKeyCount[signer] < 10, "Max PQC keys reached");

        _addPQCKey(signer, pqcPubKey, signerEcdsaPubKeyHash[signer]);
    }

    function revokePQCKey(
        address signer,
        uint256 keyIndex
    ) external onlyMasterController {
        require(keyIndex < signerPQCKeyCount[signer], "Invalid key index");
        require(signerPQCKeys[signer][keyIndex].active, "Key already revoked");

        signerPQCKeys[signer][keyIndex].active = false;
        bytes32 pqcKeyHash = keccak256(signerPQCKeys[signer][keyIndex].publicKey);

        emit PQCKeyRevoked(signer, keyIndex, pqcKeyHash);
    }

    function revokeSigner(address signer) external onlyMasterController {
        require(isAuthorizedSigner[signer], "Signer not registered");
        isAuthorizedSigner[signer] = false;

        for (uint256 i = 0; i < signerPQCKeyCount[signer]; i++) {
            signerPQCKeys[signer][i].active = false;
        }

        emit SignerRevoked(signer);
    }

    // --- Hybrid Signature Commitment ---

    function commitPQCSignature(
        bytes32 commitmentHash,
        address signer
    ) external onlyAuthorizedSigner {
        require(commitmentHash != bytes32(0), "Invalid commitment hash");
        require(!commitmentUsed[commitmentHash], "Commitment already used");

        pqcSignatureCommitments[commitmentHash] = commitmentHash;
        commitmentTimestamps[commitmentHash] = block.timestamp;
        commitmentUsed[commitmentHash] = true;

        emit PQCSignatureCommitted(commitmentHash, signer, block.timestamp);
    }

    // --- Hybrid Signature Verification ---

    function verifyHybridSignature(
        bytes32 messageHash,
        bytes calldata hybridSignature
    ) public returns (bool) {
        require(hybridSignature.length >= 65, "Signature too short");

        address signer = _recoverECDSASigner(messageHash, hybridSignature);
        require(signer != address(0), "Invalid ECDSA signature");
        require(signer == msg.sender, "Signer mismatch");

        if (hybridSignature.length == 65) {
            return true;
        }

        return _verifyPQCLayer(messageHash, hybridSignature[65:], signer);
    }

    function _recoverECDSASigner(
        bytes32 messageHash,
        bytes calldata hybridSignature
    ) internal pure returns (address) {
        bytes32 r = bytes32(hybridSignature[:32]);
        bytes32 s = bytes32(hybridSignature[32:64]);
        uint8 v = uint8(hybridSignature[64]);
        return ecrecover(messageHash, v, r, s);
    }

    function _verifyPQCSignatureViaVerifier(
        bytes32 messageHash,
        bytes calldata pqcSig,
        bytes calldata pqcPubKey
    ) internal returns (bool) {
        if (address(pqcVerifier) == address(0)) {
            return _verifyPQCCommitmentOnly(messageHash, msg.sender);
        }

        try pqcVerifier.verify(messageHash, pqcSig, pqcPubKey) returns (bool result) {
            emit PQCSignatureVerifiedViaVerifier(messageHash, msg.sender, address(pqcVerifier), result);
            return result;
        } catch {
            return false;
        }
    }

    function _verifyPQCKeyBound(
        address signer,
        bytes calldata pqcSig
    ) internal view returns (bool) {
        if (!isAuthorizedSigner[signer]) return false;

        uint256 keyCount = signerPQCKeyCount[signer];
        for (uint256 i = 0; i < keyCount; i++) {
            if (signerPQCKeys[signer][i].active) {
                return true;
            }
        }
        return false;
    }

    function _verifyPQCCommitmentOnly(
        bytes32 messageHash,
        address signer
    ) internal view returns (bool) {
        bytes32 commitment = pqcSignatureCommitments[messageHash];
        return commitment != bytes32(0) && commitmentUsed[messageHash];
    }

    function _verifyHybridPQCSignature(
        bytes32 messageHash,
        bytes calldata hybridSignature,
        address expectedSigner
    ) internal returns (bool) {
        bool ecdsaValid = _verifyECDSASignature(messageHash, hybridSignature, expectedSigner);

        if (hybridSignature.length <= 65) {
            return ecdsaValid;
        }

        bool pqcValid = _verifyPQCLayer(messageHash, hybridSignature[65:], expectedSigner);

        emit HybridPQCSignatureVerified(
            expectedSigner,
            messageHash,
            keccak256(hybridSignature),
            pqcValid
        );

        return ecdsaValid && pqcValid;
    }

    function _verifyECDSASignature(
        bytes32 messageHash,
        bytes calldata hybridSignature,
        address expectedSigner
    ) internal pure returns (bool) {
        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(messageHash);

        bytes calldata ecdsaSig = hybridSignature[:65];
        bytes32 r = bytes32(ecdsaSig[:32]);
        bytes32 s = bytes32(ecdsaSig[32:64]);
        uint8 v = uint8(ecdsaSig[64]);

        address recovered = ecrecover(digest, v, r, s);
        return recovered == expectedSigner;
    }

    function _verifyPQCLayer(
        bytes32 messageHash,
        bytes calldata pqcSection,
        address signer
    ) internal returns (bool) {
        if (!isAuthorizedSigner[signer]) return false;

        if (pqcSection.length >= 2) {
            uint256 pqcSigLen = uint256(uint16(bytes2(pqcSection[:2])));
            if (pqcSection.length >= 2 + pqcSigLen) {
                bytes calldata pqcSig = pqcSection[2:2 + pqcSigLen];

                if (pqcSection.length > 2 + pqcSigLen) {
                    bytes calldata remaining = pqcSection[2 + pqcSigLen:];
                    if (remaining.length >= 2) {
                        uint256 pqcPubKeyLen = uint256(uint16(bytes2(remaining[:2])));
                        if (remaining.length >= 2 + pqcPubKeyLen) {
                            bytes calldata pqcPubKey = remaining[2:2 + pqcPubKeyLen];
                            return _verifyPQCSignatureViaVerifier(messageHash, pqcSig, pqcPubKey);
                        }
                    }
                }

                return _verifyPQCKeyBound(signer, pqcSig);
            }
        }

        return _verifyPQCCommitmentOnly(messageHash, signer);
    }

    function _verifyHybridSignatureWithECDSARecovery(
        bytes32 messageHash,
        bytes calldata hybridSignature,
        address expectedSigner
    ) internal pure returns (bool) {
        bytes calldata ecdsaSig = hybridSignature[:65];
        bytes32 r = bytes32(ecdsaSig[:32]);
        bytes32 s = bytes32(ecdsaSig[32:64]);
        uint8 v = uint8(ecdsaSig[64]);

        address recovered = ecrecover(messageHash, v, r, s);
        return recovered == expectedSigner;
    }

    function _verifyDAOGovernanceSignature(
        bytes32 messageHash,
        bytes calldata hybridSignature,
        address expectedSigner
    ) internal returns (bool) {
        return _verifyHybridPQCSignature(messageHash, hybridSignature, expectedSigner);
    }

    // --- DAO Core Functions ---

    function getVaultBalance() external view returns (uint256) {
        return obsVaultToken.balanceOf(address(this));
    }

    function joinDAO() external {
        require(!members[msg.sender].joined, "Already a member");
        require(activeMemberCount < MAX_MEMBERS, "Max 20k members reached");

        members[msg.sender] = Member({
            joined: true,
            active: true,
            scubaCertified: false,
            lastClaimMonth: _getCurrentMonth(),
            joinTimestamp: block.timestamp
        });

        memberList.push(msg.sender);
        activeMemberCount++;

        emit MemberJoined(msg.sender, block.timestamp);
        _claimMonthlyLP(msg.sender);
    }

    function verifyScubaCertification(address memberAddress) external onlyMasterController {
        require(members[memberAddress].joined && members[memberAddress].active, "Not an active member");
        members[memberAddress].scubaCertified = true;
        emit ScubaCertificationVerified(memberAddress, block.timestamp);
    }

    function burnMembership() external {
        require(members[msg.sender].joined && members[msg.sender].active, "Not an active member");
        require(msg.sender != MASTER_CONTROLLER_WALLET, "Master controller cannot burn founding membership");
        members[msg.sender].active = false;
        if (activeMemberCount > 0) {
            activeMemberCount--;
        }
        emit MemberBurned(msg.sender, block.timestamp);
    }

    function _getCurrentMonth() public view returns (uint256) {
        uint256 secondsPerMonth = 30 days;
        return (block.timestamp / secondsPerMonth) * secondsPerMonth;
    }

    function claimMonthlyLP() external {
        require(members[msg.sender].joined && members[msg.sender].active, "Not an active DAO member");
        _claimMonthlyLP(msg.sender);
    }

    function _claimMonthlyLP(address member) internal {
        uint256 currentMonth = _getCurrentMonth();
        require(!monthlyClaimed[member][currentMonth], "Already claimed for this month");
        monthlyClaimed[member][currentMonth] = true;
        monthlyLPBal[member][currentMonth] = MONTHLY_LP_GRANT;
        emit LPtokensIssued(member, currentMonth, MONTHLY_LP_GRANT);
    }

    function getVotingPower(address account) public view returns (uint256) {
        uint256 currentMonth = _getCurrentMonth();
        return monthlyLPBal[account][currentMonth];
    }

    function createProposal(
        string memory description,
        uint256 targetLocationIndex,
        uint256 assignedHeadcount,
        uint256 allocatedBudgetDAI,
        uint256 durationDays
    ) external {
        require(!corralTargetReached, "Mission Accomplished: Target reached and locked.");
        require(members[msg.sender].joined && members[msg.sender].active, "Only active members");

        uint256 currentMonth = _getCurrentMonth();
        uint256 currentBalance = monthlyLPBal[msg.sender][currentMonth];
        require(currentBalance >= PROPOSAL_COST, "Insufficient active monthly LP tokens");

        monthlyLPBal[msg.sender][currentMonth] = currentBalance - PROPOSAL_COST;

        uint256 proposalId = ++proposalCount;
        Proposal storage p = proposals[proposalId];
        p.id = proposalId;
        p.proposer = msg.sender;
        p.description = description;
        p.targetLocationIndex = targetLocationIndex;
        p.assignedHeadcount = assignedHeadcount;
        p.allocatedBudgetDAI = allocatedBudgetDAI;
        p.deadline = block.timestamp + (durationDays * 1 days);
        p.costPaid = PROPOSAL_COST;
        p.executed = false;

        emit ProposalCreated(proposalId, msg.sender, description, assignedHeadcount, allocatedBudgetDAI, p.deadline);
    }

    function vote(uint256 proposalId, bool support) external {
        require(!corralTargetReached, "Mission Accomplished: Target reached and locked.");
        Proposal storage p = proposals[proposalId];
        require(block.timestamp < p.deadline, "Ended");
        require(!hasVotedOnProposal[proposalId][msg.sender], "Already voted");

        uint256 weight = getVotingPower(msg.sender);
        require(weight > 0, "No weight");

        uint256 currentMonth = _getCurrentMonth();
        monthlyLPBal[msg.sender][currentMonth] = 0;

        hasVotedOnProposal[proposalId][msg.sender] = true;
        p.votersList.push(msg.sender);

        if (support) {
            p.forVotes += weight;
        } else {
            p.againstVotes += weight;
        }

        emit Voted(proposalId, msg.sender, support, weight);
    }

    function depositObsToVault(uint256 amount) external {
        require(obsVaultToken.balanceOf(msg.sender) >= amount, "Insufficient OBS balance");
        require(obsVaultToken.transferFrom(msg.sender, address(this), amount), "OBS transfer to vault failed");
        emit ObsDepositedToVault(msg.sender, amount);
    }

    function checkAndUnlockFunds() external returns (bool) {
        if (fundsUnlocked) return true;
        uint256 raisedDAI = obsToken.totalRaisedDAI();
        if (raisedDAI >= FUNDING_GOAL_DAI) {
            fundsUnlocked = true;
            emit FundsUnlocked(raisedDAI);
            return true;
        }
        return false;
    }

    function unlockCoralIvF() external onlyMasterController {
        require(fundsUnlocked, "Funds not unlocked via 5B DAI bonding curve");
        require(!coralIvFUnlocked, "Already unlocked");

        coralIvFUnlocked = true;
        emit CoralIvFUnlocked(block.timestamp, "CORAL_IVF_LARVAL_SEEDING_ACTIVATED");
    }

    // --- Robot Configuration ---

    function setupRoomieRobotAndLock(
        address roomieRobotAddress,
        bytes calldata _ecdsaPubKey,
        bytes calldata _pqcPublicKey
    ) external onlyMasterController {
        require(robotConfigUpdatable, "Robot configuration updates permanently locked");
        require(roomieRobotAddress != address(0), "Invalid robot");
        require(_ecdsaPubKey.length == 64, "Invalid ECDSA public key length");
        require(_pqcPublicKey.length > 0, "Invalid PQC key");

        connectedRoomieRobotAddress = roomieRobotAddress;
        systemPermanentlyLocked = true;

        _registerSignerKeysSingle(roomieRobotAddress, _ecdsaPubKey, _pqcPublicKey);

        emit RoomieRobotLinkedAndLocked(MASTER_CONTROLLER_WALLET, roomieRobotAddress, _pqcPublicKey);
    }

    function revokeRobotConfigUpdates() external onlyMasterController {
        require(robotConfigUpdatable, "Already revoked");
        robotConfigUpdatable = false;
        emit RobotConfigUpdatesRevoked(MASTER_CONTROLLER_WALLET, block.timestamp);
    }

    function makeContractImmutable() external onlyMasterController {
        require(!systemPermanentlyLocked || connectedRoomieRobotAddress != address(0), "Robot must be configured first");
        systemPermanentlyLocked = true;
        robotConfigUpdatable = false;
        emit ContractMadeImmutable(MASTER_CONTROLLER_WALLET, block.timestamp);
    }

    // --- Hybrid PQC Robot Operations ---

    function executeRobotOperationsWithPQC(
        address recipient,
        uint256 amount,
        uint256 providedNonce,
        string calldata missionLog,
        bytes calldata hybridSignature
    ) external {
        require(fundsUnlocked, "Vault funds not unlocked via bonding curve");
        require(systemPermanentlyLocked, "System not locked");
        require(!corralTargetReached, "Mission Accomplished: Operations halted.");
        require(providedNonce == robotExecutionNonce, "Invalid nonce");
        require(recipient != address(0), "Invalid recipient");

        bytes32 messageHash = keccak256(abi.encode(
            msg.sender, recipient, amount, providedNonce, missionLog
        ));

        require(
            _verifyHybridPQCSignature(messageHash, hybridSignature, connectedRoomieRobotAddress),
            "Robot Hybrid PQC Failure"
        );

        robotExecutionNonce++;
        signerNonces[msg.sender]++;
        require(obsVaultToken.transfer(recipient, amount), "Vault transfer failed");

        emit FundsDisbursedByRobot(recipient, amount, missionLog, providedNonce);
    }

    function recordCorralDeploymentWithPQC(
        uint256 coralFragmentsCount,
        uint256 assignedHeadcount,
        string calldata coastalSectorTag,
        uint256 providedNonce,
        bytes calldata hybridSignature
    ) external {
        require(systemPermanentlyLocked, "System not locked");
        require(!corralTargetReached, "Mission Accomplished: Deployment halted.");
        require(providedNonce == robotExecutionNonce, "Invalid nonce");
        require(coralFragmentsCount > 0, "Invalid fragments count");

        bytes32 messageHash = keccak256(abi.encode(
            msg.sender, coralFragmentsCount, assignedHeadcount, coastalSectorTag, providedNonce
        ));

        require(
            _verifyHybridPQCSignature(messageHash, hybridSignature, connectedRoomieRobotAddress),
            "Robot Hybrid PQC Failure"
        );

        robotExecutionNonce++;
        signerNonces[msg.sender]++;
        uint256 deploymentId = ++deploymentCount;
        corralDeployments[deploymentId] = CorralLogisticsLog({
            deploymentId: deploymentId,
            coralFragmentsCount: coralFragmentsCount,
            assignedHeadcount: assignedHeadcount,
            timestamp: block.timestamp,
            coastalSectorTag: coastalSectorTag,
            distributedForEcologicalUseOnly: true
        });

        totalCoralFragmentsDeployed += coralFragmentsCount;

        emit CorralLogisticsLoggedByRobot(deploymentId, coralFragmentsCount, assignedHeadcount, coastalSectorTag, block.timestamp);
    }

    function reportAndEnforceCorralTarget(
        uint256 currentMeasuredIndex,
        uint256 providedNonce,
        bytes calldata hybridSignature
    ) external {
        require(systemPermanentlyLocked, "System not locked");
        require(!corralTargetReached, "Already reached");
        require(providedNonce == robotExecutionNonce, "Invalid nonce");

        bytes32 messageHash = keccak256(abi.encode(
            msg.sender, currentMeasuredIndex, providedNonce
        ));

        require(
            _verifyHybridPQCSignature(messageHash, hybridSignature, connectedRoomieRobotAddress),
            "Robot Hybrid PQC Failure"
        );

        robotExecutionNonce++;
        signerNonces[msg.sender]++;
        verifiedCurrentCorralIndex = currentMeasuredIndex;

        if (currentMeasuredIndex >= CORRAL_TARGET_INDEX) {
            corralTargetReached = true;
            emit CorralTargetReached(currentMeasuredIndex, "MISSION_SUCCESS_CORRAL_REEF_RESTORATION_COMPLETED");
        }
    }

    function robotAuthorizeProjectFunds() external {
        require(
            msg.sender == connectedRoomieRobotAddress || msg.sender == MASTER_CONTROLLER_WALLET,
            "Unauthorized: Only connected robot or master controller"
        );
        require(
            block.timestamp >= lastRobotAuthorizationTimestamp + ROBOT_AUTH_INTERVAL,
            "Robot authorization: must wait 2 months between approvals"
        );
        lastRobotAuthorizationTimestamp = block.timestamp;
        emit RobotFundsAuthorized(msg.sender, block.timestamp);
    }

    // --- DAO Governance with Hybrid PQC ---

    function executeDAOGovernanceAction(
        bytes calldata actionData,
        uint256 providedNonce,
        bytes calldata hybridSignature
    ) external onlyAuthorizedSigner {
        require(providedNonce == daoGovernanceNonce, "Invalid governance nonce");

        bytes32 messageHash = keccak256(abi.encode(
            msg.sender, actionData, providedNonce
        ));

        require(
            _verifyDAOGovernanceSignature(messageHash, hybridSignature, msg.sender),
            "DAO Governance Hybrid PQC Failure"
        );

        daoGovernanceNonce++;
        signerNonces[msg.sender]++;
    }

    // --- Emergency Recovery ---

    function setEmergencyRecoveryWallet(address _wallet) external onlyMasterController {
        require(_wallet != address(0), "Invalid wallet");
        emergencyRecoveryWallet = _wallet;
    }

    function activateEmergencyRecovery() external {
        require(
            msg.sender == MASTER_CONTROLLER_WALLET || msg.sender == emergencyRecoveryWallet,
            "Unauthorized: Master controller or recovery wallet only"
        );
        require(!emergencyRecoveryActive, "Already active");
        emergencyRecoveryActive = true;
        emit EmergencyRecoveryActivated(msg.sender, block.timestamp);
    }

    function emergencyRotatePQCKey(
        address signer,
        bytes calldata newPqcPubKey
    ) external {
        require(emergencyRecoveryActive, "Emergency recovery not active");
        require(
            msg.sender == MASTER_CONTROLLER_WALLET || msg.sender == emergencyRecoveryWallet,
            "Unauthorized: Master controller or recovery wallet only"
        );
        require(isAuthorizedSigner[signer], "Signer not registered");
        require(newPqcPubKey.length > 0, "Invalid PQC key");

        for (uint256 i = 0; i < signerPQCKeyCount[signer]; i++) {
            if (signerPQCKeys[signer][i].active) {
                signerPQCKeys[signer][i].active = false;
            }
        }

        _addPQCKey(signer, newPqcPubKey, signerEcdsaPubKeyHash[signer]);

        emit PQCKeyRegistered(signer, signerPQCKeyCount[signer] - 1, keccak256(newPqcPubKey), signerEcdsaPubKeyHash[signer]);
    }

    // --- Getters ---

    function getSignerPQCKey(
        address signer,
        uint256 index
    ) external view returns (
        bytes memory publicKey,
        bytes32 boundEcdsaKeyHash,
        uint256 registeredAt,
        bool active
    ) {
        require(index < signerPQCKeyCount[signer], "Invalid index");
        PQCKeyRegistration storage reg = signerPQCKeys[signer][index];
        return (reg.publicKey, reg.boundEcdsaKeyHash, reg.registeredAt, reg.active);
    }

    function getSignerPQCKeys(address signer) external view returns (bytes[] memory) {
        uint256 count = signerPQCKeyCount[signer];
        bytes[] memory keys = new bytes[](count);
        for (uint256 i = 0; i < count; i++) {
            keys[i] = signerPQCKeys[signer][i].publicKey;
        }
        return keys;
    }

    function getPQCSignatureCommitment(bytes32 commitmentHash) external view returns (
        bytes32 commitment,
        uint256 timestamp,
        bool used
    ) {
        return (
            pqcSignatureCommitments[commitmentHash],
            commitmentTimestamps[commitmentHash],
            commitmentUsed[commitmentHash]
        );
    }

    function getDAOGovernanceNonce() external view returns (uint256) {
        return daoGovernanceNonce;
    }

    function incrementDAOGovernanceNonce() external onlyMasterController {
        daoGovernanceNonce++;
    }

    function getSignerNonce(address signer) external view returns (uint256) {
        return signerNonces[signer];
    }

    function isSignerAuthorized(address signer) external view returns (bool) {
        return isAuthorizedSigner[signer];
    }

    function getSignerECDSAPubKeyHash(address signer) external view returns (bytes32) {
        return signerEcdsaPubKeyHash[signer];
    }

    function getSignerPQCKeyCount(address signer) external view returns (uint256) {
        return signerPQCKeyCount[signer];
    }
}
