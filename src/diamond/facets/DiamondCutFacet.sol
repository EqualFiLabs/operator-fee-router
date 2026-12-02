// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IDiamondCut} from "../interfaces/IDiamondCut.sol";
import {IRouterErrors} from "../interfaces/IRouterErrors.sol";
import {LibDiamond} from "../libraries/LibDiamond.sol";
import {FacetCut} from "../shared/RouterTypes.sol";

/// @notice Authority-only upgrades, permanently disabled by `finalize()`.
contract DiamondCutFacet is IDiamondCut {
    function diamondCut(FacetCut[] calldata cuts, address init, bytes calldata initCalldata) external {
        LibDiamond.enforceAuthority();
        if (LibDiamond.cutsDisabled()) revert IRouterErrors.CutsDisabled();
        LibDiamond.diamondCut(cuts, init, initCalldata);
    }
}
