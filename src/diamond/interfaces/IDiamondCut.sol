// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {FacetCut} from "../shared/RouterTypes.sol";

/// @notice EIP-2535 cut interface.
interface IDiamondCut {
    event DiamondCut(FacetCut[] diamondCut, address init, bytes initCalldata);

    function diamondCut(FacetCut[] calldata cuts, address init, bytes calldata initCalldata) external;
}
