// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IERC20 } from "./IERC20.sol";

/// @title SafeERC20 (minimal local implementation)
/// @notice Checked ERC-20 calls for tokens that return false, return nothing,
///         or (USDT-style) refuse a nonzero-to-nonzero approve.
/// @dev Modeled on the well-known OpenZeppelin SafeERC20 semantics, implemented
///      locally because OpenZeppelin is not vendored in this repo.
library SafeERC20 {
    error SafeERC20FailedOperation(address token);

    function safeTransfer(IERC20 token, address to, uint256 amount) internal {
        _callOptionalReturnBool(token, abi.encodeCall(IERC20.transfer, (to, amount)));
    }

    function safeTransferFrom(IERC20 token, address from, address to, uint256 amount) internal {
        _callOptionalReturnBool(token, abi.encodeCall(IERC20.transferFrom, (from, to, amount)));
    }

    /// @notice Sets allowance to `amount`, resetting to zero first when the token
    ///         rejects a direct nonzero-to-nonzero change.
    function forceApprove(IERC20 token, address spender, uint256 amount) internal {
        if (!_tryApprove(token, spender, amount)) {
            _callOptionalReturnBool(token, abi.encodeCall(IERC20.approve, (spender, 0)));
            _callOptionalReturnBool(token, abi.encodeCall(IERC20.approve, (spender, amount)));
        }
    }

    function _tryApprove(IERC20 token, address spender, uint256 amount) private returns (bool) {
        (bool success, bytes memory returndata) =
            address(token).call(abi.encodeCall(IERC20.approve, (spender, amount)));
        if (!success) return false;
        if (returndata.length == 0) return true;
        return abi.decode(returndata, (bool));
    }

    function _callOptionalReturnBool(IERC20 token, bytes memory data) private {
        (bool success, bytes memory returndata) = address(token).call(data);
        if (!success) revert SafeERC20FailedOperation(address(token));
        if (returndata.length != 0 && !abi.decode(returndata, (bool))) {
            revert SafeERC20FailedOperation(address(token));
        }
    }
}
