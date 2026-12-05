// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {LibGuard} from "../libraries/LibGuard.sol";

/// @notice Stateless modifiers shared by router facets. All state lives in namespaced storage.
abstract contract RouterModifiers {
    modifier nonReentrant() {
        LibGuard.enter();
        _;
        LibGuard.exit();
    }

    modifier onlyAuthority() {
        LibGuard.enforceAuthority();
        _;
    }

    modifier onlyAssetManager() {
        LibGuard.enforceAssetManager();
        _;
    }
}
