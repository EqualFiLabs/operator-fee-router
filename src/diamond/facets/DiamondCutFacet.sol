// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IDiamondCut} from "../interfaces/IDiamondCut.sol";
import {LibDiamond} from "../libraries/LibDiamond.sol";
import {FacetCut} from "../shared/RouterTypes.sol";

/// @notice Authority-only upgrades, permanently disabled by `finalize()`.
contract DiamondCutFacet is IDiamondCut {
    /// @dev `LibDiamond.diamondCut` reverts with `CutsDisabled` after finalization.
    function diamondCut(FacetCut[] calldata cuts, address init, bytes calldata initCalldata) external {
        LibDiamond.enforceAuthority();
        LibDiamond.diamondCut(cuts, init, initCalldata);
    }
}
