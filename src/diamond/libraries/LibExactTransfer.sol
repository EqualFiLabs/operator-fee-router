// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IRouterErrors} from "../interfaces/IRouterErrors.sol";

/// @notice ERC-20 movements that must change both balances by exactly the requested amount.
library LibExactTransfer {
    using SafeERC20 for IERC20;

    function pullExact(address asset, address from, uint256 amount) internal {
        IERC20 token = IERC20(asset);
        uint256 senderBefore = token.balanceOf(from);
        uint256 receiverBefore = token.balanceOf(address(this));
        token.safeTransferFrom(from, address(this), amount);
        _requireExact(
            asset, amount, senderBefore, token.balanceOf(from), receiverBefore, token.balanceOf(address(this))
        );
    }

    function pushExact(address asset, address to, uint256 amount) internal {
        IERC20 token = IERC20(asset);
        uint256 senderBefore = token.balanceOf(address(this));
        uint256 receiverBefore = token.balanceOf(to);
        token.safeTransfer(to, amount);
        _requireExact(asset, amount, senderBefore, token.balanceOf(address(this)), receiverBefore, token.balanceOf(to));
    }

    function _requireExact(
        address asset,
        uint256 amount,
        uint256 senderBefore,
        uint256 senderAfter,
        uint256 receiverBefore,
        uint256 receiverAfter
    ) private pure {
        uint256 spent = senderBefore >= senderAfter ? senderBefore - senderAfter : 0;
        uint256 received = receiverAfter >= receiverBefore ? receiverAfter - receiverBefore : 0;
        if (spent != amount || received != amount) {
            revert IRouterErrors.InexactTokenTransfer(asset, amount, spent, received);
        }
    }
}
