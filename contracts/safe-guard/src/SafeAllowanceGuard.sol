// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @notice Minimal Safe operation enum shape used by Safe transactions.
/// @dev Locally defined for this self-contained example; ABI-compatible with
///      the uint8 operation field used by Safe's public Guard interface.
enum SafeOperation {
    Call,
    DelegateCall
}

/// @notice Minimal Safe Guard interface shape.
/// @dev Modeled on Safe's public GuardManager/Guard interface shape
///      (checkTransaction + checkAfterExecution). This is a local minimal
///      definition for a standalone proof, not an import from Safe contracts.
interface ISafeGuard {
    function checkTransaction(
        address to,
        uint256 value,
        bytes memory data,
        SafeOperation operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address payable refundReceiver,
        bytes memory signatures,
        address msgSender
    ) external;

    function checkAfterExecution(bytes32 txHash, bool success) external;

    function supportsInterface(bytes4 interfaceId) external view returns (bool);
}

/// @title SafeAllowanceGuard
/// @notice A Safe Guard that enforces an ERC20 allowance/spend policy on
///         Safe transactions: per-transaction cap, daily cap, and a
///         counterparty allowlist for direct ERC20 approve/transfer/
///         transferFrom calls made by the Safe.
/// @dev Local proof only. The guard inspects the top-level Safe transaction
///      calldata. It denies delegatecalls, validates direct ERC20 spend
///      selectors, reserves the checked amount in checkTransaction, and
///      commits or releases that reservation in checkAfterExecution.
contract SafeAllowanceGuard is ISafeGuard {
    address public immutable safe;
    address public owner;

    uint256 public perTransactionCap;
    uint256 public dailyCap;

    uint256 public currentDay;
    uint256 public spentToday;
    uint256 public pendingAmount;
    uint256 public pendingDay;
    bool public hasPending;

    mapping(address => bool) public allowedCounterparty;

    bytes4 private constant APPROVE_SELECTOR = 0x095ea7b3; // approve(address,uint256)
    bytes4 private constant TRANSFER_SELECTOR = 0xa9059cbb; // transfer(address,uint256)
    bytes4 private constant TRANSFER_FROM_SELECTOR = 0x23b872dd; // transferFrom(address,address,uint256)
    bytes4 private constant INCREASE_ALLOWANCE_SELECTOR = 0x39509351; // increaseAllowance(address,uint256)

    error NotSafe();
    error NotOwner();
    error DelegateCallNotAllowed();
    error MalformedCalldata();
    error CounterpartyNotAllowed(address counterparty);
    error PerTransactionCapExceeded(uint256 amount, uint256 cap);
    error DailyCapExceeded(uint256 amount, uint256 remaining);
    error TransferFromSourceNotSafe(address from);

    event CapsUpdated(uint256 perTransactionCap, uint256 dailyCap);
    event CounterpartyUpdated(address indexed counterparty, bool allowed);
    event SpendReserved(uint256 amount, uint256 day);
    event SpendCommitted(uint256 amount, uint256 day);
    event SpendReleased(uint256 amount, uint256 day);

    constructor(address safe_, address owner_, uint256 perTransactionCap_, uint256 dailyCap_) {
        safe = safe_;
        owner = owner_;
        perTransactionCap = perTransactionCap_;
        dailyCap = dailyCap_;
        currentDay = _today();
    }

    modifier onlySafe() {
        if (msg.sender != safe) revert NotSafe();
        _;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    function setCaps(uint256 perTransactionCap_, uint256 dailyCap_) external onlyOwner {
        perTransactionCap = perTransactionCap_;
        dailyCap = dailyCap_;
        emit CapsUpdated(perTransactionCap_, dailyCap_);
    }

    function setCounterparty(address counterparty, bool allowed) external onlyOwner {
        allowedCounterparty[counterparty] = allowed;
        emit CounterpartyUpdated(counterparty, allowed);
    }

    function supportsInterface(bytes4 interfaceId) external pure override returns (bool) {
        return interfaceId == type(ISafeGuard).interfaceId || interfaceId == 0x01ffc9a7;
    }

    function checkTransaction(
        address,
        uint256,
        bytes memory data,
        SafeOperation operation,
        uint256,
        uint256,
        uint256,
        address,
        address payable,
        bytes memory,
        address
    ) external override onlySafe {
        if (operation == SafeOperation.DelegateCall) revert DelegateCallNotAllowed();
        if (data.length < 4) return;

        bytes4 selector = _selector(data);
        (bool isSpendPath, address counterparty, uint256 amount) = _parseSpendPath(selector, data);
        if (!isSpendPath) return;
        if (amount == 0) return; // Revokes and zero-value calls cannot spend.

        if (!allowedCounterparty[counterparty]) revert CounterpartyNotAllowed(counterparty);
        if (amount > perTransactionCap) revert PerTransactionCapExceeded(amount, perTransactionCap);

        uint256 day = _effectiveDay();
        uint256 spent = _spentOn(day);
        uint256 remaining = dailyCap > spent ? dailyCap - spent : 0;
        if (amount > remaining) revert DailyCapExceeded(amount, remaining);

        if (hasPending && pendingDay == day) {
            pendingAmount += amount;
        } else {
            pendingAmount = amount;
            pendingDay = day;
            hasPending = true;
        }
        emit SpendReserved(amount, day);
    }

    function checkAfterExecution(bytes32, bool success) external override onlySafe {
        if (!hasPending) return;
        uint256 amount = pendingAmount;
        uint256 day = pendingDay;
        hasPending = false;
        pendingAmount = 0;

        if (success) {
            spentToday = (day == currentDay ? spentToday : 0) + amount;
            currentDay = day;
            emit SpendCommitted(amount, day);
        } else {
            emit SpendReleased(amount, day);
        }
    }

    function _parseSpendPath(bytes4 selector, bytes memory data)
        internal
        view
        returns (bool isSpendPath, address counterparty, uint256 amount)
    {
        if (selector == APPROVE_SELECTOR || selector == INCREASE_ALLOWANCE_SELECTOR) {
            if (data.length < 68) revert MalformedCalldata();
            counterparty = _addressAt(data, 4);
            amount = _uintAt(data, 36);
            return (true, counterparty, amount);
        }
        if (selector == TRANSFER_SELECTOR) {
            if (data.length < 68) revert MalformedCalldata();
            counterparty = _addressAt(data, 4);
            amount = _uintAt(data, 36);
            return (true, counterparty, amount);
        }
        if (selector == TRANSFER_FROM_SELECTOR) {
            if (data.length < 100) revert MalformedCalldata();
            address from = _addressAt(data, 4);
            if (from != safe) revert TransferFromSourceNotSafe(from);
            counterparty = _addressAt(data, 36);
            amount = _uintAt(data, 68);
            return (true, counterparty, amount);
        }
        return (false, address(0), 0);
    }

    function _selector(bytes memory data) internal pure returns (bytes4 selector) {
        assembly {
            selector := mload(add(data, 0x20))
        }
    }

    function _addressAt(bytes memory data, uint256 offset) internal pure returns (address value) {
        uint256 word = _uintAt(data, offset);
        value = address(uint160(word));
    }

    function _uintAt(bytes memory data, uint256 offset) internal pure returns (uint256 value) {
        assembly {
            value := mload(add(add(data, 0x20), offset))
        }
    }

    function _today() internal view returns (uint256) {
        return block.timestamp / 1 days;
    }

    function _effectiveDay() internal view returns (uint256) {
        uint256 today = _today();
        return today > currentDay ? today : currentDay;
    }

    function _spentOn(uint256 day) internal view returns (uint256) {
        uint256 spent = day == currentDay ? spentToday : 0;
        if (hasPending && pendingDay == day) spent += pendingAmount;
        return spent;
    }
}
