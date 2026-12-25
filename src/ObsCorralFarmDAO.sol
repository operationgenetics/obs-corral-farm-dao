// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.24;

/*//////////////////////////////////////////////////////////////////////////
                    OBS CORRAL FARM DAO  --  ARBITRUM ONE
        Zero-argument constructor. Every parameter is hardcoded below.
        Deploy = compile + sign. Nothing else to configure, ever.
//////////////////////////////////////////////////////////////////////////*/

interface IBondingCurve {
    function totalRaisedDAI() external view returns (uint256);
    function totalDaiCollected() external view returns (uint256);
    function daiReserve() external view returns (uint256);
}

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

/// @notice Optional post-quantum verifier (e.g. ML-DSA / Dilithium). May be a
///         precompile shim or a verifier contract. Installed pre-seal only.
interface IPQCVerifier {
    function verify(bytes32 messageHash, bytes calldata signature, bytes calldata publicKey)
        external
        view
        returns (bool);
}

contract ObsCorralFarmDAO {
    /*//////////////////////////////////////////////////////////////
                          HARDCODED ADDRESSES
    //////////////////////////////////////////////////////////////*/

    /// @notice OBS token ($0BS). Serves as BOTH the bonding-curve oracle and the vault asset.
    address public constant OBS_TOKEN = 0x57f77AeD5605Be539C055A56fB267D38d794Ec4A;

    /// @notice Default Pqcwots PQC verifier (ML-DSA / Dilithium-style) wired at deploy.
    address public constant DEFAULT_PQC_VERIFIER = 0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588;
    /// @notice Spec-name alias.
    address public constant PQC_VERIFIER = 0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588;

    /// @notice The only wallet that may configure the robot, and only until sealing.
    address public constant MASTER_CONTROLLER_WALLET = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    /// @notice Spec-name alias.
    address public constant ROBOT_ADMIN = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;

    /*//////////////////////////////////////////////////////////////
                        HARDCODED CHARTER RULES
    //////////////////////////////////////////////////////////////*/

    uint256 public constant FUNDING_GOAL_DAI = 5_000_000_000e18; // 5B DAI unlocks the vault
    uint256 public constant BONDING_CURVE_THRESHOLD_DAI = 5_000_000_000e18; // spec alias
    uint256 public constant MONTHLY_LP_GRANT = 100e18; // 100 LP issued per member per month
    uint256 public constant PROPOSAL_COST = 50e18; // 50 LP burned to open a proposal
    uint256 public constant PROPOSAL_COST_LP = 50e18; // spec alias
    uint256 public constant MAX_MEMBERS = 20_000;
    uint256 public constant MONTH = 30 days; // LP expires at each month boundary
    uint256 public constant ROBOT_AUTH_INTERVAL = 60 days; // MCU re-authorizes every 2 months
    uint256 public constant BIMONTHLY_INTERVAL = 60 days; // spec alias
    uint256 public constant MIN_TRANCHE_INTERVAL = 60 days; // min 60-day interval between tranche authorizations/spends
    uint256 public constant MAX_WINDOW_BPS = 250; // <=2.5% of vault per 2-month window (stricter than 10%)
    uint256 public constant MAX_BIMONTHLY_BPS = 1000; // spec ceiling reference (contract enforces stricter 2.5%)
    uint256 public constant IVF_RESERVE_BPS = 1500; // 15% of vault reserved for coral IVF
    uint256 public constant QUORUM_BPS = 500; // 5% of circulating monthly LP
    uint256 public constant MIN_QUORUM_LP = 100e18;
    uint256 public constant MAX_HEADCOUNT_PER_SITE = 250; // anti-congestion cap per dive site
    uint256 public constant MAX_MILESTONES = 24;
    uint256 public constant MIN_VOTE_DAYS = 3;
    uint256 public constant MAX_VOTE_DAYS = 30;

    string public constant HQ_LOCATION = "Tucson, Arizona - largest coral facility on earth";
    string public constant OFF_GRID_SYSTEMS =
        "100% off-grid: solar arrays, industrial battery storage, atmospheric water generation";
    string public constant LOGISTICS_TECH =
        "Autonomous Tesla Semis, temperature-controlled, coast-to-coast US reef delivery";
    string public constant INNOVATIONS =
        "AI + quantum-sim eco-friendly underwater glue, coral IVF larval seeding, off-grid regional nodes";
    string public constant MEMBERSHIP_RULE =
        "Members can never be kicked. A member may only burn their own seat to free it for another.";

    /*//////////////////////////////////////////////////////////////
                                 TYPES
    //////////////////////////////////////////////////////////////*/

    enum Category {
        Reef,
        CoralIVF,
        Glue,
        Logistics,
        OffGrid,
        Trip
    }

    struct Member {
        bool joined;
        bool active;
        bool scubaCertified;
        uint64 joinedAt;
    }

    struct Proposal {
        address proposer;
        address payee;
        Category category;
        bool finalized;
        bool passed;
        uint64 deadline;
        uint32 headcount;
        uint32 siteId;
        uint8 milestones;
        uint256 budgetOBS;
        uint256 quorumSnapshot;
        uint256 forVotes;
        uint256 againstVotes;
        string description;
    }

    struct Project {
        uint64 proposalId;
        address payee;
        Category category;
        bool completed;
        uint8 milestones;
        uint8 milestonesDone;
        uint64 lastTrancheAt;
        uint256 budgetOBS;
        uint256 released;
    }

    struct PQCKey {
        bytes publicKey;
        bytes32 boundEcdsaKeyHash;
        uint64 registeredAt;
        bool active;
    }

    /*//////////////////////////////////////////////////////////////
                                 STATE
    //////////////////////////////////////////////////////////////*/

    IBondingCurve public constant CURVE = IBondingCurve(OBS_TOKEN);
    IERC20 public constant VAULT_TOKEN = IERC20(OBS_TOKEN);

    // --- membership ---
    mapping(address => Member) public members;
    address[] public memberList;
    uint256 public activeMemberCount;

    // --- monthly LP (expires at month boundary; balance is keyed by month) ---
    mapping(address => mapping(uint256 => uint256)) public monthlyLP;
    mapping(address => mapping(uint256 => bool)) public monthlyClaimed;

    // --- governance ---
    uint256 public proposalCount;
    mapping(uint256 => Proposal) public proposals;
    mapping(uint256 => mapping(address => uint256)) public stakedOn;
    mapping(uint256 => mapping(address => bool)) public voteDirection;
    mapping(uint256 => mapping(address => bool)) public hasStaked;

    // --- trips / congestion control ---
    mapping(uint256 => address[]) public tripRoster;
    mapping(uint256 => mapping(address => bool)) public onTrip;

    // --- treasury ---
    bool public fundsUnlocked;
    uint256 public totalDisbursed;
    mapping(Category => uint256) public disbursedByCategory;

    // --- projects ---
    uint256 public projectCount;
    mapping(uint256 => Project) public projects;
    mapping(uint256 => bool) public proposalActivated;

    // --- robot / MCU ---
    address public roomieRobot;
    uint256 public robotNonce;
    uint256 public lastRobotAuthAt;
    uint256 public windowStart;
    uint256 public windowSpent;
    uint256 public windowCap;

    // --- sealing ---
    bool public sealedForever;
    bool public robotConfigured;

    // --- hybrid PQC ---
    IPQCVerifier public pqcVerifier;
    mapping(address => bool) public isAuthorizedSigner;
    mapping(address => bytes32) public signerEcdsaKeyHash;
    mapping(address => PQCKey[]) internal signerKeys;
    /// @dev Exactly one PQC key is active per signer at a time, so the active key
    ///      hash is tracked directly. Avoids an unbounded loop in signature checks.
    mapping(address => bytes32) public activeKeyHash;
    mapping(bytes32 => uint256) public commitBlock;
    mapping(bytes32 => bool) public commitUsed;

    uint256 private _lock = 1;

    // --- mission completion ---
    uint256 public totalFragmentsDeployed;
    uint256 public deploymentCount;

    /*//////////////////////////////////////////////////////////////
                                 ERRORS
    //////////////////////////////////////////////////////////////*/

    error NotMaster();
    error Sealed();
    error NotSealed();
    error AlreadyMember();
    error NotMember();
    error DaoFull();
    error AlreadyClaimed();
    error InsufficientLP();
    error BadParams();
    error VotingClosed();
    error VotingOpen();
    error DirectionLocked();
    error AlreadyFinalized();
    error NotFinalized();
    error ProposalFailed();
    error FundsLocked();
    error RobotNotSet();
    error AuthExpired();
    error AuthTooSoon();
    error TrancheTooSoon();
    error WindowCapExceeded();
    error IVFReserveBreach();
    error ProjectDone();
    error BadNonce();
    error BadSignature();
    error PQCFailed();
    error KeyNotRegistered();
    error NotCertified();
    error TripFull();
    error AlreadyOnTrip();
    error TransferFailed();
    error Reentrancy();
    error AlreadyActivated();

    /*//////////////////////////////////////////////////////////////
                                 EVENTS
    //////////////////////////////////////////////////////////////*/

    event MemberJoined(address indexed member);
    event MembershipBurned(address indexed member);
    event ScubaCertified(address indexed member, address indexed attestedBy);
    event LPIssued(address indexed member, uint256 indexed month, uint256 amount);

    /// @dev Topic layout (LOG3): topic0 = signature, topic1 = id, topic2 = proposer;
    ///      data = abi.encode(category, budgetOBS, deadline). Off-chain decoders MUST use
    ///      this layout, not an ABI whose `indexed` flags happen to be stale.
    event ProposalCreated(
        uint256 indexed id, address indexed proposer, Category category, uint256 budgetOBS, uint256 deadline
    );

    /// @dev Topic layout (LOG3): topic1 = id, topic2 = voter; data = abi.encode(support, weight).
    event Voted(uint256 indexed id, address indexed voter, bool support, uint256 weight);

    /// @dev Topic layout (LOG2): topic1 = id; data = abi.encode(passed, forVotes, againstVotes, quorum).
    ///      Finalization is the lifecycle transition off-chain APIs must mirror.
    event ProposalFinalized(uint256 indexed id, bool passed, uint256 forVotes, uint256 againstVotes, uint256 quorum);
    event TripEnrolled(uint256 indexed proposalId, address indexed member, uint256 seat);
    event VaultDeposit(address indexed from, uint256 amount);
    event FundsUnlockedAtGoal(uint256 raisedDAI);
    event RobotConfigured(address indexed robot, bytes32 pqcKeyHash);
    event SealedForever(uint256 timestamp);
    event RobotAuthorized(uint256 windowStart, uint256 windowCap);
    event ProjectActivated(
        uint256 indexed projectId, uint256 indexed proposalId, address payee, uint256 budgetOBS, uint8 milestones
    );
    event MilestoneReleased(uint256 indexed projectId, uint8 milestone, uint256 amount, string evidence);
    event ProjectCompleted(uint256 indexed projectId, uint256 totalReleased);
    event CoralDeployed(uint256 indexed id, uint256 fragments, uint32 siteId, uint32 divers);
    event PQCKeyRegistered(address indexed signer, uint256 index, bytes32 keyHash);
    event PQCKeyRevoked(address indexed signer, uint256 index);
    event PQCVerifierSet(address indexed verifier);
    event PQCCommitted(bytes32 indexed commitment, uint256 blockNumber);
    event HybridVerified(address indexed signer, bytes32 messageHash, bytes32 pqcKeyHash);

    /*//////////////////////////////////////////////////////////////
                               MODIFIERS
    //////////////////////////////////////////////////////////////*/

    modifier onlyMaster() {
        if (msg.sender != MASTER_CONTROLLER_WALLET) revert NotMaster();
        if (sealedForever) revert Sealed();
        _;
    }

    modifier nonReentrant() {
        if (_lock != 1) revert Reentrancy();
        _lock = 2;
        _;
        _lock = 1;
    }

    modifier onlyActiveMember() {
        Member storage m = members[msg.sender];
        if (!m.joined || !m.active) revert NotMember();
        _;
    }

    /*//////////////////////////////////////////////////////////////
                              CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    /// @dev Zero arguments by design. Deployment needs only the file path + a signature.
    constructor() {
        lastRobotAuthAt = block.timestamp;
        pqcVerifier = IPQCVerifier(DEFAULT_PQC_VERIFIER);
        emit PQCVerifierSet(DEFAULT_PQC_VERIFIER);
        _enroll(MASTER_CONTROLLER_WALLET);
        members[MASTER_CONTROLLER_WALLET].scubaCertified = true;
    }

    /*//////////////////////////////////////////////////////////////
                              MEMBERSHIP
    //////////////////////////////////////////////////////////////*/

    /// @notice Non-payable: membership costs LP, never ETH. Sending value reverts,
    ///         so callers (UI included) must send `value: 0`.
    function joinDAO() external {
        _enroll(msg.sender);
    }

    function _enroll(address who) internal {
        if (members[who].joined) revert AlreadyMember();
        if (activeMemberCount >= MAX_MEMBERS) revert DaoFull();

        members[who] = Member({joined: true, active: true, scubaCertified: false, joinedAt: uint64(block.timestamp)});
        memberList.push(who);
        unchecked {
            ++activeMemberCount;
        }
        emit MemberJoined(who);
        _issueLP(who);
    }

    /// @notice A member may burn their own seat. There is no kick function anywhere
    ///         in this contract: no address, including the master wallet or the robot,
    ///         can remove another member.
    function burnMembership() external onlyActiveMember {
        members[msg.sender].active = false;
        unchecked {
            --activeMemberCount;
        }
        emit MembershipBurned(msg.sender);
    }

    /// @notice Pre-seal the master wallet attests certification; post-seal only the
    ///         robot MCU can, via `robotAttestScuba`.
    function verifyScubaCertification(address who) external onlyMaster {
        if (!members[who].joined) revert NotMember();
        members[who].scubaCertified = true;
        emit ScubaCertified(who, msg.sender);
    }

    /*//////////////////////////////////////////////////////////////
                        MONTHLY LP  (EXPIRING)
    //////////////////////////////////////////////////////////////*/

    /// @notice Month bucket. LP is keyed by bucket, so an unused balance is
    ///         unreachable once the month rolls over -- it expires automatically.
    function currentMonth() public view returns (uint256) {
        return block.timestamp / MONTH;
    }

    function claimMonthlyLP() external onlyActiveMember {
        _issueLP(msg.sender);
    }

    function _issueLP(address who) internal {
        uint256 mo = currentMonth();
        if (monthlyClaimed[who][mo]) revert AlreadyClaimed();
        monthlyClaimed[who][mo] = true;
        monthlyLP[who][mo] = MONTHLY_LP_GRANT;
        emit LPIssued(who, mo, MONTHLY_LP_GRANT);
    }

    /// @notice Unspent LP for this month. 1 LP == 1 vote.
    function votingPower(address who) public view returns (uint256) {
        return monthlyLP[who][currentMonth()];
    }

    function quorumRequired() public view returns (uint256) {
        uint256 q = (activeMemberCount * MONTHLY_LP_GRANT * QUORUM_BPS) / 10_000;
        return q < MIN_QUORUM_LP ? MIN_QUORUM_LP : q;
    }

    /*//////////////////////////////////////////////////////////////
                              GOVERNANCE
    //////////////////////////////////////////////////////////////*/

    function createProposal(
        string calldata description,
        Category category,
        address payee,
        uint32 siteId,
        uint32 headcount,
        uint256 budgetOBS,
        uint8 milestones,
        uint256 votingDays
    ) external onlyActiveMember returns (uint256 id) {
        if (headcount > MAX_HEADCOUNT_PER_SITE) revert BadParams();
        if (votingDays < MIN_VOTE_DAYS || votingDays > MAX_VOTE_DAYS) revert BadParams();
        if (budgetOBS > 0) {
            // A funded proposal must name its recipient and split into sane tranches.
            if (payee == address(0)) revert BadParams();
            if (milestones == 0 || milestones > MAX_MILESTONES) revert BadParams();
            if (budgetOBS < milestones) revert BadParams();
        }

        uint256 mo = currentMonth();
        uint256 bal = monthlyLP[msg.sender][mo];
        if (bal < PROPOSAL_COST) revert InsufficientLP();
        unchecked {
            monthlyLP[msg.sender][mo] = bal - PROPOSAL_COST;
        }

        id = ++proposalCount;
        Proposal storage p = proposals[id];
        p.proposer = msg.sender;
        p.category = category;
        p.siteId = siteId;
        p.headcount = headcount;
        p.payee = payee;
        p.budgetOBS = budgetOBS;
        p.milestones = milestones;
        // Snapshot quorum at creation so later joins or burns cannot move the bar.
        p.quorumSnapshot = quorumRequired();
        p.deadline = uint64(block.timestamp + votingDays * 1 days);
        p.description = description;

        emit ProposalCreated(id, msg.sender, category, budgetOBS, p.deadline);
    }

    /// @notice Stake LP as votes, 1 LP == 1 vote. Splittable across proposals.
    ///         Direction is locked per proposal after your first stake on it.
    function vote(uint256 id, bool support, uint256 lpAmount) external onlyActiveMember {
        Proposal storage p = proposals[id];
        if (p.deadline == 0 || block.timestamp >= p.deadline) revert VotingClosed();
        if (lpAmount == 0) revert BadParams();

        if (hasStaked[id][msg.sender]) {
            if (voteDirection[id][msg.sender] != support) revert DirectionLocked();
        } else {
            hasStaked[id][msg.sender] = true;
            voteDirection[id][msg.sender] = support;
        }

        uint256 mo = currentMonth();
        uint256 bal = monthlyLP[msg.sender][mo];
        if (bal < lpAmount) revert InsufficientLP();
        unchecked {
            monthlyLP[msg.sender][mo] = bal - lpAmount;
            stakedOn[id][msg.sender] += lpAmount;
        }

        if (support) p.forVotes += lpAmount;
        else p.againstVotes += lpAmount;

        emit Voted(id, msg.sender, support, lpAmount);
    }

    function finalizeProposal(uint256 id) external {
        Proposal storage p = proposals[id];
        if (p.deadline == 0) revert BadParams();
        if (block.timestamp < p.deadline) revert VotingOpen();
        if (p.finalized) revert AlreadyFinalized();

        uint256 q = p.quorumSnapshot;
        bool ok = p.forVotes > p.againstVotes && p.forVotes >= q;
        p.finalized = true;
        p.passed = ok;

        emit ProposalFinalized(id, ok, p.forVotes, p.againstVotes, q);
    }

    /*//////////////////////////////////////////////////////////////
                       TRIPS / CONGESTION CONTROL
    //////////////////////////////////////////////////////////////*/

    /// @notice Enroll on a passed trip. Scuba certification is enforced on-chain,
    ///         and the roster is capped at the headcount the DAO voted for, which
    ///         is itself capped at MAX_HEADCOUNT_PER_SITE to spread divers out.
    function enrollInTrip(uint256 id) external onlyActiveMember {
        Proposal storage p = proposals[id];
        if (!p.finalized) revert NotFinalized();
        if (!p.passed) revert ProposalFailed();
        if (!members[msg.sender].scubaCertified) revert NotCertified();
        if (onTrip[id][msg.sender]) revert AlreadyOnTrip();
        if (tripRoster[id].length >= p.headcount) revert TripFull();

        onTrip[id][msg.sender] = true;
        tripRoster[id].push(msg.sender);
        emit TripEnrolled(id, msg.sender, tripRoster[id].length);
    }

    function rosterOf(uint256 id) external view returns (address[] memory) {
        return tripRoster[id];
    }

    /*//////////////////////////////////////////////////////////////
                                 VAULT
    //////////////////////////////////////////////////////////////*/

    function vaultBalance() public view returns (uint256) {
        return VAULT_TOKEN.balanceOf(address(this));
    }

    /// @dev Tolerates non-standard ERC20s that return no value on success, and
    ///      refuses to treat a call into a codeless address as a successful move.
    function _safeCall(bytes memory payload) private {
        if (OBS_TOKEN.code.length == 0) revert TransferFailed();
        (bool ok, bytes memory ret) = OBS_TOKEN.call(payload);
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TransferFailed();
    }

    function depositObsToVault(uint256 amount) external nonReentrant {
        if (amount == 0) revert BadParams();
        _safeCall(abi.encodeCall(IERC20.transferFrom, (msg.sender, address(this), amount)));
        emit VaultDeposit(msg.sender, amount);
    }

    /// @notice Reads real OBS bonding-curve DAI raised.
    ///         Tries totalDaiCollected() then daiReserve() via staticcall/try-catch.
    function bondingCurveRaised() public view returns (uint256 raised) {
        (bool ok, bytes memory ret) = OBS_TOKEN.staticcall(abi.encodeWithSignature("totalDaiCollected()"));
        if (ok && ret.length >= 32) {
            raised = abi.decode(ret, (uint256));
            if (raised > 0) return raised;
        }
        (ok, ret) = OBS_TOKEN.staticcall(abi.encodeWithSignature("daiReserve()"));
        if (ok && ret.length >= 32) {
            raised = abi.decode(ret, (uint256));
            if (raised > 0) return raised;
        }
        // Legacy fallback for older OBS curve ABI
        try CURVE.totalRaisedDAI() returns (uint256 legacy) {
            if (legacy > raised) return legacy;
        } catch {}
        return raised;
    }

    /// @notice Unlocks the vault once the OBS bonding curve has raised 5B DAI.
    ///         Uses real OBS bonding-curve API (totalDaiCollected/daiReserve). No fake deposits.
    function checkAndUnlockFunds() external returns (bool) {
        if (fundsUnlocked) return true;
        uint256 raised = bondingCurveRaised();
        if (raised >= FUNDING_GOAL_DAI) {
            fundsUnlocked = true;
            emit FundsUnlockedAtGoal(raised);
            return true;
        }
        return false;
    }

    /*//////////////////////////////////////////////////////////////
                       ROBOT SETUP  &  SEALING
    //////////////////////////////////////////////////////////////*/

    /// @notice Register the Roomie humanoid's MCU. Callable immediately after deploy
    ///         with placeholder keys, and re-callable to swap in the real hardware
    ///         keys when the robot arrives -- until `revokeUpdatesAndSealForever`.
    ///         Only the PUBLIC key lives on chain. Biometric templates never leave
    ///         the MCU and are never written here.
    function setupRoomieRobotAndLock(address robot, bytes calldata ecdsaPubKey, bytes calldata pqcPubKey)
        external
        onlyMaster
    {
        if (robot == address(0) || ecdsaPubKey.length != 64 || pqcPubKey.length == 0) revert BadParams();
        // The registered ECDSA public key must actually belong to the robot address,
        // so a mismatched or attacker-supplied key can never be bound to the MCU.
        if (address(uint160(uint256(keccak256(ecdsaPubKey)))) != robot) revert BadParams();

        // Fully retire the previously configured robot so a stale MCU can never sign.
        address old = roomieRobot;
        if (old != address(0)) {
            isAuthorizedSigner[old] = false;
            activeKeyHash[old] = bytes32(0);
            PQCKey[] storage ok = signerKeys[old];
            for (uint256 i; i < ok.length; ++i) {
                if (ok[i].active) {
                    ok[i].active = false;
                    emit PQCKeyRevoked(old, i);
                }
            }
        }

        roomieRobot = robot;
        robotConfigured = true;

        bytes32 eHash = keccak256(ecdsaPubKey);
        signerEcdsaKeyHash[robot] = eHash;
        isAuthorizedSigner[robot] = true;
        _addKey(robot, pqcPubKey, eHash);

        emit RobotConfigured(robot, keccak256(pqcPubKey));
    }

    /// @notice Update robot PQC public key (ROBOT_ADMIN only, revocable before seal).
    function updateRobotPqcKey(bytes calldata newPqcKey) external onlyMaster {
        _replaceRobotPqcKey(newPqcKey);
    }

    /// @notice Spec-name alias: update DAO/robot PQC public key (ROBOT_ADMIN only, revocable before seal).
    function updateDaoPqcPublicKey(bytes calldata newPqcKey) external onlyMaster {
        _replaceRobotPqcKey(newPqcKey);
    }

    /// @notice Spec-name alias.
    function updateRoomiePqcKey(bytes calldata newPqcKey) external onlyMaster {
        _replaceRobotPqcKey(newPqcKey);
    }

    function _replaceRobotPqcKey(bytes calldata newPqcKey) internal {
        if (roomieRobot == address(0) || newPqcKey.length == 0) revert BadParams();
        bytes32 eHash = signerEcdsaKeyHash[roomieRobot];
        bytes32 old = activeKeyHash[roomieRobot];
        if (old != bytes32(0)) {
            PQCKey[] storage keys = signerKeys[roomieRobot];
            for (uint256 i; i < keys.length; ++i) {
                if (keys[i].active && keccak256(keys[i].publicKey) == old) {
                    keys[i].active = false;
                    emit PQCKeyRevoked(roomieRobot, i);
                    break;
                }
            }
        }
        _addKey(roomieRobot, newPqcKey, eHash);
        emit RobotConfigured(roomieRobot, keccak256(newPqcKey));
    }

    /// @notice Set or replace the PQC verifier pre-seal. Pass address(0) to fall back
    ///         to commit-reveal mode (no on-chain verifier).
    function setPQCVerifier(address verifier) external onlyMaster {
        pqcVerifier = IPQCVerifier(verifier);
        emit PQCVerifierSet(verifier);
    }

    /// @notice IRREVERSIBLE. Revokes all update permission and makes the contract
    ///         permanently immutable. After this call the master wallet has no
    ///         powers whatsoever and no key -- including the robot's -- can ever
    ///         be rotated. Requires the robot to be configured first.
    function revokeUpdatesAndSealForever() external {
        if (msg.sender != MASTER_CONTROLLER_WALLET) revert NotMaster();
        if (sealedForever) revert Sealed();
        if (!robotConfigured) revert RobotNotSet();
        sealedForever = true;
        emit SealedForever(block.timestamp);
    }

    /// @notice Spec-name alias.
    function revokeAndUpdatePermissions() external {
        if (msg.sender != MASTER_CONTROLLER_WALLET) revert NotMaster();
        if (sealedForever) revert Sealed();
        if (!robotConfigured) revert RobotNotSet();
        sealedForever = true;
        emit SealedForever(block.timestamp);
    }

    function _addKey(address signer, bytes memory pubKey, bytes32 eHash) internal {
        activeKeyHash[signer] = keccak256(pubKey);
        signerKeys[signer].push(
            PQCKey({publicKey: pubKey, boundEcdsaKeyHash: eHash, registeredAt: uint64(block.timestamp), active: true})
        );
        emit PQCKeyRegistered(signer, signerKeys[signer].length - 1, keccak256(pubKey));
    }

    function signerKeyCount(address signer) external view returns (uint256) {
        return signerKeys[signer].length;
    }

    function signerKeyAt(address signer, uint256 i)
        external
        view
        returns (bytes memory publicKey, bytes32 boundEcdsaKeyHash, uint64 registeredAt, bool active)
    {
        PQCKey storage k = signerKeys[signer][i];
        return (k.publicKey, k.boundEcdsaKeyHash, k.registeredAt, k.active);
    }

    /*//////////////////////////////////////////////////////////////
                      HYBRID PQC SIGNATURE LAYER
    //////////////////////////////////////////////////////////////*/

    /// @notice Commit to a PQC signature one block ahead of revealing it.
    ///         commitment = keccak256(signer, messageHash, keccak256(pqcSig), keccak256(pqcPubKey))
    ///         The preimage is blinded, so committing leaks nothing and front-running
    ///         a commitment gains an attacker nothing.
    function commitPQCSignature(bytes32 commitment) external {
        if (commitment == bytes32(0)) revert BadParams();
        // Idempotent: anyone may relay a (blinded) commitment, and a duplicate must
        // not revert the legitimate signer's own transaction.
        if (commitBlock[commitment] != 0) return;
        commitBlock[commitment] = block.number;
        emit PQCCommitted(commitment, block.number);
    }

    /// @dev Hybrid signature layout, all lengths big-endian uint16:
    ///      [0..65)  ECDSA (r,s,v) over the EIP-191 digest of messageHash
    ///      [65..67) pqcSigLen
    ///      [67..67+pqcSigLen)      PQC signature
    ///      [..+2)   pqcPubKeyLen
    ///      [..]     PQC public key
    ///
    ///      BOTH layers are mandatory. There is no ECDSA-only path: a 65-byte
    ///      signature reverts. The PQC public key must hash to a registered,
    ///      still-active key bound to that signer.
    function _verifyHybrid(bytes32 messageHash, bytes calldata sig, address expected) internal returns (bool) {
        if (sig.length < 69) revert BadSignature();

        // --- layer 1: ECDSA over the EIP-191 personal-sign digest ---
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", messageHash));
        bytes32 r = bytes32(sig[0:32]);
        bytes32 s = bytes32(sig[32:64]);
        uint8 v = uint8(sig[64]);
        // reject malleable high-s and bad v
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) revert BadSignature();
        if (v != 27 && v != 28) revert BadSignature();
        address rec = ecrecover(digest, v, r, s);
        if (rec == address(0) || rec != expected) revert BadSignature();
        if (!isAuthorizedSigner[expected]) revert KeyNotRegistered();

        // --- parse the PQC section ---
        uint256 sigLen = uint256(uint16(bytes2(sig[65:67])));
        uint256 off = 67 + sigLen;
        if (sig.length < off + 2) revert BadSignature();
        bytes calldata pqcSig = sig[67:off];
        uint256 keyLen = uint256(uint16(bytes2(sig[off:off + 2])));
        if (sig.length < off + 2 + keyLen || keyLen == 0 || sigLen == 0) revert BadSignature();
        bytes calldata pqcPubKey = sig[off + 2:off + 2 + keyLen];

        // --- layer 2: the key must be a registered, active key for this signer ---
        bytes32 keyHash = keccak256(pqcPubKey);
        if (!_hasActiveKey(expected, keyHash)) revert KeyNotRegistered();

        // --- layer 2b: verify the PQC signature itself ---
        if (address(pqcVerifier) != address(0)) {
            // Native on-chain verification through the installed verifier.
            if (!pqcVerifier.verify(messageHash, pqcSig, pqcPubKey)) revert PQCFailed();
        } else {
            // No verifier installed: require a prior-block commit-reveal that binds
            // this exact signature to this exact message, signer and key. Single use.
            bytes32 c = keccak256(abi.encode(expected, messageHash, keccak256(pqcSig), keyHash));
            uint256 cb = commitBlock[c];
            if (cb == 0 || cb >= block.number || commitUsed[c]) revert PQCFailed();
            commitUsed[c] = true;
        }

        emit HybridVerified(expected, messageHash, keyHash);
        return true;
    }

    function _hasActiveKey(address signer, bytes32 keyHash) internal view returns (bool) {
        return keyHash != bytes32(0) && activeKeyHash[signer] == keyHash;
    }

    /// @dev Every robot action funnels through here: seal check, nonce, hybrid PQC.
    ///      Robot actions require msg.sender == roomieRobot (native ECDSA/Arbitrum tx sender)
    ///      AND a valid hybrid PQC proof bound to the on-chain stored public key.
    function _robotGate(bytes32 messageHash, uint256 nonce, bytes calldata sig) internal {
        if (msg.sender != roomieRobot) revert BadSignature();
        if (!sealedForever) revert NotSealed();
        if (roomieRobot == address(0)) revert RobotNotSet();
        if (nonce != robotNonce) revert BadNonce();
        _verifyHybrid(messageHash, sig, roomieRobot);
        unchecked {
            ++robotNonce;
        }
    }

    /*//////////////////////////////////////////////////////////////
                    ROBOT: BIOMETRIC RE-AUTHORIZATION
    //////////////////////////////////////////////////////////////*/

    /// @notice The MCU (holding the biometric templates locally) re-authorizes
    ///         spending exactly once every 2 months. Disbursement is impossible
    ///         outside an open window, so funds cannot drain continuously and the
    ///         token cannot be dumped by an unattended robot.
    function robotAuthorizeSpending(uint256 nonce, bytes calldata sig) external {
        if (block.timestamp < lastRobotAuthAt + ROBOT_AUTH_INTERVAL) revert AuthTooSoon();

        bytes32 h = keccak256(abi.encode(block.chainid, address(this), "AUTH", nonce));
        _robotGate(h, nonce, sig);

        lastRobotAuthAt = block.timestamp;
        windowStart = block.timestamp;
        windowSpent = 0;
        windowCap = (vaultBalance() * MAX_WINDOW_BPS) / 10_000;

        emit RobotAuthorized(windowStart, windowCap);
    }

    function authorizationActive() public view returns (bool) {
        return windowStart != 0 && block.timestamp <= windowStart + ROBOT_AUTH_INTERVAL;
    }

    function robotAttestScuba(address who, uint256 nonce, bytes calldata sig) external {
        bytes32 h = keccak256(abi.encode(block.chainid, address(this), "SCUBA", who, nonce));
        _robotGate(h, nonce, sig);
        if (!members[who].joined) revert NotMember();
        members[who].scubaCertified = true;
        emit ScubaCertified(who, roomieRobot);
    }

    /*//////////////////////////////////////////////////////////////
                  ROBOT: PROJECT EXECUTION WITH TIMEOUTS
    //////////////////////////////////////////////////////////////*/

    /// @notice The robot turns a PASSED proposal into a funded project. It cannot
    ///         invent projects: the proposal must exist, be finalized and have
    ///         passed the LP vote. This is how the voting system is enforced.
    function robotActivateProject(uint256 proposalId, uint256 nonce, bytes calldata sig)
        external
        returns (uint256 projectId)
    {
        bytes32 h = keccak256(abi.encode(block.chainid, address(this), "ACTIVATE", proposalId, nonce));
        _robotGate(h, nonce, sig);

        Proposal storage p = proposals[proposalId];
        if (!p.finalized) revert NotFinalized();
        if (!p.passed) revert ProposalFailed();
        if (p.budgetOBS == 0) revert BadParams();
        // A proposal funds exactly one project. Without this the robot could
        // re-activate the same approved budget indefinitely.
        if (proposalActivated[proposalId]) revert AlreadyActivated();
        proposalActivated[proposalId] = true;

        address payee = p.payee;
        projectId = ++projectCount;
        projects[projectId] = Project({
            proposalId: uint64(proposalId),
            payee: payee,
            category: p.category,
            completed: false,
            milestones: p.milestones,
            milestonesDone: 0,
            lastTrancheAt: 0,
            budgetOBS: p.budgetOBS,
            released: 0
        });

        emit ProjectActivated(projectId, proposalId, payee, p.budgetOBS, p.milestones);
    }

    /// @notice Release one milestone tranche. Funds are metered out over the life
    ///         of the project and the final tranche only lands when every milestone
    ///         is done -- the project cannot be paid out in a lump sum.
    function robotCompleteMilestone(uint256 projectId, string calldata evidence, uint256 nonce, bytes calldata sig)
        external
        nonReentrant
    {
        bytes32 h = keccak256(abi.encode(block.chainid, address(this), "MILESTONE", projectId, evidence, nonce));
        _robotGate(h, nonce, sig);

        if (!fundsUnlocked) revert FundsLocked();
        if (!authorizationActive()) revert AuthExpired();

        Project storage pr = projects[projectId];
        if (pr.milestones == 0) revert BadParams();
        if (pr.completed) revert ProjectDone();
        if (block.timestamp < pr.lastTrancheAt + MIN_TRANCHE_INTERVAL) revert TrancheTooSoon();

        uint8 next = pr.milestonesDone + 1;
        uint256 amount = next == pr.milestones ? pr.budgetOBS - pr.released : pr.budgetOBS / pr.milestones;

        // anti-dump: cap spend within the 2-month authorization window
        if (windowSpent + amount > windowCap) revert WindowCapExceeded();

        // coral IVF floor: non-IVF spending may never eat the reserved portion
        uint256 bal = vaultBalance();
        if (pr.category != Category.CoralIVF) {
            uint256 reserve = (bal * IVF_RESERVE_BPS) / 10_000;
            if (bal - amount < reserve) revert IVFReserveBreach();
        }

        // Checks-effects-interactions: every state write lands before the transfer.
        bool finished = next >= pr.milestones;
        pr.milestonesDone = next;
        pr.released += amount;
        pr.lastTrancheAt = uint64(block.timestamp);
        pr.completed = finished;
        windowSpent += amount;
        totalDisbursed += amount;
        disbursedByCategory[pr.category] += amount;

        _safeCall(abi.encodeCall(IERC20.transfer, (pr.payee, amount)));

        emit MilestoneReleased(projectId, next, amount, evidence);
        if (finished) emit ProjectCompleted(projectId, pr.released);
    }

    /// @notice Log a real-world coral outplanting. Divers are checked against the
    ///         trip roster size the DAO voted for.
    function robotRecordDeployment(
        uint256 proposalId,
        uint256 fragments,
        uint32 divers,
        uint256 nonce,
        bytes calldata sig
    ) external {
        bytes32 h = keccak256(abi.encode(block.chainid, address(this), "DEPLOY", proposalId, fragments, divers, nonce));
        _robotGate(h, nonce, sig);

        Proposal storage p = proposals[proposalId];
        if (!p.finalized || !p.passed) revert ProposalFailed();
        if (fragments == 0 || divers > p.headcount) revert BadParams();

        unchecked {
            ++deploymentCount;
            totalFragmentsDeployed += fragments;
        }
        emit CoralDeployed(deploymentCount, fragments, p.siteId, divers);
    }

    /*//////////////////////////////////////////////////////////////
                                GETTERS
    //////////////////////////////////////////////////////////////*/

    function memberCount() external view returns (uint256) {
        return memberList.length;
    }

    function remainingWindowAllowance() external view returns (uint256) {
        if (!authorizationActive() || windowSpent >= windowCap) return 0;
        return windowCap - windowSpent;
    }

    function nextAuthorizationAt() external view returns (uint256) {
        return lastRobotAuthAt + ROBOT_AUTH_INTERVAL;
    }
}
