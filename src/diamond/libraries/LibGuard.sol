// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {IRouterErrors} from "../interfaces/IRouterErrors.sol";
import {RouterConstants} from "../shared/RouterTypes.sol";
import {LibDiamond} from "./LibDiamond.sol";
import {LibRouterStorage} from "./LibRouterStorage.sol";

/// @notice Diamond-wide reentrancy lock and caller checks.
library LibGuard {
    uint256 internal constant NOT_ENTERED = 1;
    uint256 internal constant ENTERED = 2;

    function enter() internal {
        LibRouterStorage.Layout storage l = LibRouterStorage.layout();
        if (l.reentrancyStatus != NOT_ENTERED) revert IRouterErrors.Reentrancy();
        l.reentrancyStatus = ENTERED;
    }

    function exit() internal {
        LibRouterStorage.layout().reentrancyStatus = NOT_ENTERED;
    }

    function enforceAuthority() internal view {
        LibDiamond.enforceAuthority();
    }

    /// @notice The authority, or any account holding `PROPOSER_ROLE` on an AccessControl authority.
    /// @dev The role lookup is a tolerant static call, so a non-AccessControl authority fails closed.
    function enforceAssetManager() internal view {
        address currentAuthority = LibDiamond.authority();
        if (msg.sender == currentAuthority) return;
        if (currentAuthority.code.length != 0) {
            (bool success, bytes memory result) = currentAuthority.staticcall(
                abi.encodeCall(IAccessControl.hasRole, (RouterConstants.PROPOSER_ROLE, msg.sender))
            );
            if (success && result.length == 32 && abi.decode(result, (uint256)) == 1) return;
        }
        revert IRouterErrors.Unauthorized(msg.sender);
    }
}
