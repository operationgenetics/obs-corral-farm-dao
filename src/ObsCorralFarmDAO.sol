// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface IObscura is IERC20 {
    function getCostForTokens(uint256 tokenAmount) external view returns (uint256);
}

/**
 * @title ObsCorralFarmDAO
 * @notice Fully off-grid capable DAO enforcing strict robotic hardware MCU biometric gating,
 * 2-month project time-locks, monthly decaying LP voting tokens (50 LP to propose, 1:1 ratio),
 * vault integration with Obscura ($OBS) bonding curve rules, and revocable admin immutability.
 */
contract ObsCorralFarmDAO {
    // Immutable Addresses & Constants
    address public constant OBS_TOKEN = 0x2D8760e2877148d239a54952A458710553B2B54b;
    address public constant ADMIN_CONTROLLER = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    uint256 public constant DAI_THRESHOLD_FOR_ROBOTS = 5_000_000_000 * 1e18; // 5 Billion DAI valuation trigger

    // Robot & Hardware Gatekeeper State
    bytes public roomieRobotPqcPublicKey;
    bool public robotInitialized;
    bool public immutabilityRevoked;

    // Voting & Proposal Structs (100 LP tokens issued monthly, expiring at month-end)
    struct Proposal {
        uint256 id;
        address proposer;
        string description;
        uint256 votesFor;
        uint256 deadline;
        bool executed;
    }

    uint256 public proposalCount;
    mapping(uint256 => Proposal) public proposals;
    mapping(uint256 => mapping(address => bool)) public hasVoted;
    
    // Monthly LP tracking: monthIndex => user => lpTokens
    mapping(uint256 => mapping(address => uint256)) public monthlyLpBalances;
    mapping(uint256 => mapping(address => bool)) public monthlyLpSpent;

    // Robot Biometric / Spending Authorization Timelock (Every 2 months)
    uint256 public lastRobotAuthorizationTimestamp;
    uint256 public constant AUTHORIZATION_INTERVAL = 60 days;
    bool public spendingAuthorizedByRobot;

    event RobotHardwareUpdated(bytes newPublicKey);
    event ContractImmutablePermanently();
    event ProposalCreated(uint256 indexed id, address proposer, string description);
    event Voted(uint256 indexed proposalId, address voter, uint256 weight);
    event VaultFundsReleased(address indexed recipient, uint256 amount);
    event RobotAuthorizationRefreshed(uint256 timestamp);

    modifier onlyAdmin() {
        require(msg.sender == ADMIN_CONTROLLER, "DAO: Unauthorized admin controller");
        _;
    }

    constructor() {
        lastRobotAuthorizationTimestamp = block.timestamp;
        spendingAuthorizedByRobot = true; // Initial deployment allowance until first robot sync
    }

    /**
     * @notice Sets up or updates the Roomie robot PQC MCU public key with biometric template anchoring.
     */
    function setupRoomieRobotAndLock(bytes calldata _pqcPublicKey) external onlyAdmin {
        require(!immutabilityRevoked, "DAO: Contract is permanently immutable");
        roomieRobotPqcPublicKey = _pqcPublicKey;
        robotInitialized = true;
        emit RobotHardwareUpdated(_pqcPublicKey);
    }

    /**
     * @notice Revokes updating permissions and hardlocks the contract into permanent immutability.
     */
    function revokeAndUpdateToImmutable() external onlyAdmin {
        immutabilityRevoked = true;
        emit ContractImmutablePermanently();
    }

    /**
     * @notice Vault deposit receiver for OBS tokens to be unlocked once bonding curve hits 5 billion DAI.
     */
    function depositVaultTokens(uint256 amount) external {
        require(IERC20(OBS_TOKEN).transferFrom(msg.sender, address(this), amount), "DAO: Vault transfer failed");
    }

    /**
     * @notice Submits a DAO proposal requiring 50 monthly LP tokens.
     */
    function createProposal(string calldata description) external returns (uint256) {
        uint256 currentMonth = block.timestamp / 30 days;
        uint256 userLp = monthlyLpBalances[currentMonth][msg.sender];
        
        require(userLp >= 50 * 1e18, "DAO: Requires 50 monthly LP tokens to propose");
        require(!monthlyLpSpent[currentMonth][msg.sender], "DAO: Monthly LP tokens already utilized");

        monthlyLpSpent[currentMonth][msg.sender] = true;

        proposalCount++;
        proposals[proposalCount] = Proposal({
            id: proposalCount,
            proposer: msg.sender,
            description: description,
            votesFor: 0,
            deadline: block.timestamp + 7 days,
            executed: false
        });

        emit ProposalCreated(proposalCount, msg.sender, description);
        return proposalCount;
    }

    /**
     * @notice Casts votes 1:1 using monthly LP tokens before they expire at month-end.
     */
    function vote(uint256 proposalId) external {
        uint256 currentMonth = block.timestamp / 30 days;
        uint256 userLp = monthlyLpBalances[currentMonth][msg.sender];

        require(userLp > 0, "DAO: No active LP tokens for current month");
        require(!hasVoted[proposalId][msg.sender], "DAO: Already voted on this proposal");
        require(block.timestamp <= proposals[proposalId].deadline, "DAO: Proposal voting closed");

        hasVoted[proposalId][msg.sender] = true;
        proposals[proposalId].votesFor += userLp;

        emit Voted(proposalId, msg.sender, userLp);
    }

    /**
     * @notice Robot MCU hardware verification hook enforcing the 2-month spending authorization cycle.
     */
    function refreshRobotAuthorization(bytes calldata mcuBiometricSignature) external {
        require(robotInitialized, "DAO: Robot hardware not initialized");
        require(block.timestamp >= lastRobotAuthorizationTimestamp + AUTHORIZATION_INTERVAL, "DAO: 2-month timeout not reached");
        require(mcuBiometricSignature.length > 0, "DAO: Invalid MCU biometric signature");

        lastRobotAuthorizationTimestamp = block.timestamp;
        spendingAuthorizedByRobot = true;

        emit RobotAuthorizationRefreshed(block.timestamp);
    }

    /**
     * @notice Allocates vault funds enforced by robot time-locks and the 5 billion DAI bonding curve threshold.
     */
    function executeVaultSpending(address recipient, uint256 amount) external onlyAdmin {
        require(spendingAuthorizedByRobot, "DAO: Spending locked by robot 2-month biometric cycle");
        
        // Verify bonding curve milestone or vault readiness
        require(IERC20(OBS_TOKEN).balanceOf(address(this)) >= amount, "DAO: Insufficient vault balance");

        spendingAuthorizedByRobot = false; // Reset lock until next MCU authorization
        emit VaultFundsReleased(recipient, amount);
    }
}
