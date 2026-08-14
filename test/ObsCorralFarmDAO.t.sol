// SPDX-License-Identifier: AGPLv3-3.0
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../ObsCorralFarmDAO.sol";

contract MockBindingCurveToken is IBindingCurveToken {
    uint256 public raisedDAI;

    function setRaisedDAI(uint256 amount) external {
        raisedDAI = amount;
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
    ObsCorralFarmDAO corralDAO;
    MockBindingCurveToken mockToken;
    MockERC20 mockDai;

    address master = 0xBe53702c6f57aF155410f883f38f92414d39E3d5;
    address member1 = address(0x1);
    address member2 = address(0x2);
    address robot = address(0x999);

    function setUp() public {
        mockToken = new MockBindingCurveToken();
        mockDai = new MockERC20();
        
        vm.prank(master);
        corralDAO = new ObsCorralFarmDAO(address(mockToken));
    }

    function testMemberJoinAndScuba() public {
        vm.prank(member1);
        corralDAO.joinDAO();

        (bool joined, bool active, bool scubaCertified, , ) = corralDAO.members(member1);
        assertTrue(joined);
        assertTrue(active);
        assertFalse(scubaCertified);

        vm.prank(master);
        corralDAO.verifyScubaCertification(member1);

        (, , bool certifiedAfter, , ) = corralDAO.members(member1);
        assertTrue(certifiedAfter);
    }

    function testBurnMembership() public {
        vm.prank(member1);
        corralDAO.joinDAO();

        vm.prank(member1);
        corralDAO.burnMembership();

        (, bool active, , , ) = corralDAO.members(member1);
        assertFalse(active);
        assertEq(corralDAO.activeMemberCount(), 0);
    }

    function testBondingCurveUnlockAndCoralIvF() public {
        mockToken.setRaisedDAI(5_000_000_000 * 10**18);
        assertTrue(corralDAO.checkAndUnlockFunds());
        assertTrue(corralDAO.fundsUnlocked());

        vm.prank(master);
        corralDAO.unlockCoralIvF();
        assertTrue(corralDAO.coralIvFUnlocked());
    }

    function testRoomieRobotLockAndOperationsWithPQC() public {
        mockToken.setRaisedDAI(5_000_000_000 * 10**18);
        corralDAO.checkAndUnlockFunds();

        bytes memory pqcKey = hex"1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef";

        vm.prank(master);
        corralDAO.setupRoomieRobotAndLock(robot, pqcKey);

        assertTrue(corralDAO.systemPermanentlyLocked());

        mockDai.mint(address(corralDAO), 1000 * 10**18);

        uint256 nonce = corralDAO.robotExecutionNonce();
        string memory missionStr = "Deploying coral funds";
        bytes memory missionBytes = bytes(missionStr);
        
        bytes32 messageHash = keccak256(abi.encodePacked(robot, address(mockDai), member1, uint256(500 * 10**18), nonce, missionBytes));
        bytes memory signature = abi.encodePacked(messageHash, hex"01");

        vm.prank(robot);
        corralDAO.executeRobotOperationsWithPQC(
            address(mockDai), member1, 500 * 10**18, nonce, missionStr, signature
        );

        assertEq(mockDai.balanceOf(member1), 500 * 10**18);
        assertEq(corralDAO.robotExecutionNonce(), 1);
    }
}
