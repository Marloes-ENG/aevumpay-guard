// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Test double for tUSD8: a plain ERC-20 whose decimals are a constructor argument.
/// @dev    Deliberately includes two adversarial switches used by the guard's tests:
///           - `feeBips` makes transfers deliver less than they debit (fee-on-transfer), which is
///             how a hostile token upgrade would behave;
///           - `hookTarget`/`hookData` calls back into the guard from inside `transfer`, which is
///             how a hostile token upgrade would attempt reentrancy.
///         Neither switch changes the contract's ABI, only its behaviour, exactly like a proxy
///         upgrade the vault cannot inspect.
contract MockERC20 {
    string public name;
    string public symbol;
    uint8 public immutable decimals;

    uint256 public totalSupply;
    mapping(address account => uint256) public balanceOf;
    mapping(address account => mapping(address spender => uint256)) public allowance;

    uint256 public feeBips;
    address public hookTarget;
    bytes public hookData;
    bool private _inHook;

    bool public lastHookSucceeded;
    bytes public lastHookReturnData;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    constructor(string memory name_, string memory symbol_, uint8 decimals_) {
        name = name_;
        symbol = symbol_;
        decimals = decimals_;
    }

    function mint(address to, uint256 amount) external {
        totalSupply += amount;
        balanceOf[to] += amount;
        emit Transfer(address(0), to, amount);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        return _move(msg.sender, to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        require(allowed >= amount, "MockERC20: insufficient allowance");
        if (allowed != type(uint256).max) {
            allowance[from][msg.sender] = allowed - amount;
        }
        return _move(from, to, amount);
    }

    // --- adversarial switches -------------------------------------------------------------

    function setFeeBips(uint256 bps) external {
        feeBips = bps;
    }

    function setHook(address target, bytes calldata data) external {
        hookTarget = target;
        hookData = data;
    }

    function clearHook() external {
        hookTarget = address(0);
        delete hookData;
    }

    // --- internals -------------------------------------------------------------------------

    function _move(address from, address to, uint256 amount) private returns (bool) {
        require(balanceOf[from] >= amount, "MockERC20: insufficient balance");

        uint256 fee = (amount * feeBips) / 10_000;
        uint256 net = amount - fee;

        balanceOf[from] -= amount;
        balanceOf[to] += net;
        if (fee != 0) {
            totalSupply -= fee; // burned, as a fee-on-transfer token would
        }
        emit Transfer(from, to, net);

        if (hookTarget != address(0) && !_inHook) {
            _inHook = true;
            (bool ok, bytes memory ret) = hookTarget.call(hookData);
            lastHookSucceeded = ok;
            lastHookReturnData = ret;
            _inHook = false;
        }

        return true;
    }
}
