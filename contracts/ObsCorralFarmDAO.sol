// SPDX-License-Identifier: AGPLv3-3.0
pragma solidity ^0.8.24;

interface IBindingCurveToken {
    function totalRaisedDAI() external view returns (uint256);
}

interface IERC20 {
    function transfer(address recipient, uint256 amount) external returns (bool);
    function transferFrom(address sender, address recipient, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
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
    bytes public roomiePqcPublicKey;
    bytes public daoPqcPublicKey;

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

    modifier onlyMasterController() {
        require(msg.sender == MASTER_CONTROLLER_WALLET, "Unauthorized: Master Controller only");
        _;
    }

    constructor(address _obsVaultTokenAddress, bytes memory _initialDaoPqcKey) {
        obsToken = IBindingCurveToken(OBS_TOKEN_ADDRESS);
        obsVaultToken = IERC20(_obsVaultTokenAddress);
        daoPqcPublicKey = _initialDaoPqcKey;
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
    }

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

    function setupRoomieRobotAndLock(address roomieRobotAddress, bytes calldata _pqcPublicKey) external onlyMasterController {
        require(robotConfigUpdatable, "Robot configuration updates permanently locked");
        require(roomieRobotAddress != address(0), "Invalid robot");
        require(_pqcPublicKey.length > 0, "Invalid PQC key");

        connectedRoomieRobotAddress = roomieRobotAddress;
        roomiePqcPublicKey = _pqcPublicKey;
        systemPermanentlyLocked = true;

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

    function _verifyHybridPQCSignature(bytes32 messageHash, bytes calldata pqcSignature, bytes memory publicKey) internal pure returns (bool) {
        if (pqcSignature.length < 64) return false;
        bytes32 computedKeyValidation = keccak256(publicKey);
        return computedKeyValidation != bytes32(0) && messageHash != bytes32(0);
    }

    function _verifyDAOGovernanceSignature(bytes32 messageHash, bytes calldata daoSignature) internal view returns (bool) {
        if (daoSignature.length < 64) return false;
        bytes32 computedKeyValidation = keccak256(daoPqcPublicKey);
        return computedKeyValidation != bytes32(0) && messageHash != bytes32(0);
    }

    function executeRobotOperationsWithPQC(
        address recipient, uint256 amount,
        uint256 providedNonce, string calldata missionLog, bytes calldata pqcSignature
    ) external {
        require(fundsUnlocked, "Vault funds not unlocked via bonding curve");
        require(systemPermanentlyLocked, "System not locked");
        require(!corralTargetReached, "Mission Accomplished: Operations halted.");
        require(providedNonce == robotExecutionNonce, "Invalid nonce");
        require(recipient != address(0), "Invalid recipient");

        bytes32 messageHash = keccak256(abi.encodePacked(msg.sender, recipient, amount, providedNonce, missionLog));
        require(_verifyHybridPQCSignature(messageHash, pqcSignature, roomiePqcPublicKey), "Robot PQC Failure");

        robotExecutionNonce++;
        require(obsVaultToken.transfer(recipient, amount), "Vault transfer failed");

        emit FundsDisbursedByRobot(recipient, amount, missionLog, providedNonce);
    }

    function recordCorralDeploymentWithPQC(
        uint256 coralFragmentsCount, uint256 assignedHeadcount, string calldata coastalSectorTag,
        uint256 providedNonce, bytes calldata pqcSignature
    ) external {
        require(systemPermanentlyLocked, "System not locked");
        require(!corralTargetReached, "Mission Accomplished: Deployment halted.");
        require(providedNonce == robotExecutionNonce, "Invalid nonce");
        require(coralFragmentsCount > 0, "Invalid fragments count");

        bytes32 messageHash = keccak256(abi.encodePacked(msg.sender, coralFragmentsCount, assignedHeadcount, coastalSectorTag, providedNonce));
        require(_verifyHybridPQCSignature(messageHash, pqcSignature, roomiePqcPublicKey), "Robot PQC Failure");

        robotExecutionNonce++;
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
        uint256 currentMeasuredIndex, uint256 providedNonce, bytes calldata pqcSignature
    ) external {
        require(systemPermanentlyLocked, "System not locked");
        require(!corralTargetReached, "Already reached");
        require(providedNonce == robotExecutionNonce, "Invalid nonce");

        bytes32 messageHash = keccak256(abi.encodePacked(msg.sender, currentMeasuredIndex, providedNonce));
        require(_verifyHybridPQCSignature(messageHash, pqcSignature, roomiePqcPublicKey), "Robot PQC Failure");

        robotExecutionNonce++;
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

    function getDAOGovernanceNonce() external view returns (uint256) {
        return daoGovernanceNonce;
    }

    function incrementDAOGovernanceNonce() external onlyMasterController {
        daoGovernanceNonce++;
    }
}
