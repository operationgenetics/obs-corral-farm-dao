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
    function mint(address to, uint256 amount) external { balances[to] += amount; }
    function transfer(address recipient, uint256 amount) external override returns (bool) {
        require(balances[msg.sender] >= amount, "Insufficient balance");
        balances[msg.sender] -= amount;
        balances[recipient] += amount;
        return true;
    }
    function balanceOf(address account) external view override returns (uint256) { return balances[account]; }
}

contract ObsCorralFarmDAOTest is Test {
    ObsCorralFarmDAO dao;
    MockBindingCurve bindingCurve;

    address masterController = 0xBe53702c6f57aF155410f883f38f92414d39E3d5;

    function setUp() public {
        bindingCurve = new MockBindingCurve();
        dao = new ObsCorralFarmDAO(address(bindingCurve));
    }

    function test_MemberJoinAndBurn() public {
        address diver = address(0x222);
        vm.prank(diver);
        dao.joinDAO();
        
        (bool joined, bool active, , , ) = dao.members(diver);
        assertTrue(joined);
        assertTrue(active);
        assertEq(dao.getVotingPower(diver), 100 * 10**18);

        vm.prank(diver);
        dao.burnMembership();
        
        (, bool activeAfterBurn, , , ) = dao.members(diver);
        assertFalse(activeAfterBurn);
    }
}
