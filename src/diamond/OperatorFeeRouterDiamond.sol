// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRouterErrors} from "./interfaces/IRouterErrors.sol";
import {LibDiamond} from "./libraries/LibDiamond.sol";
import {FacetCut} from "./shared/RouterTypes.sol";

/// @notice EIP-2535 Diamond for the Operator Fee Router. Holds all router state and reward tokens.
/// @dev The constructor installs every facet and runs the initializer, so no deployer ever holds configuration power.
contract OperatorFeeRouterDiamond {
    constructor(address authority_, FacetCut[] memory cuts, address init, bytes memory initCalldata) {
        LibDiamond.initializeAuthority(authority_);
        LibDiamond.diamondCut(cuts, init, initCalldata);
    }

    receive() external payable {
        revert IRouterErrors.NativeAssetUnsupported();
    }

    fallback() external payable {
        if (msg.value != 0) revert IRouterErrors.NativeAssetUnsupported();
        address facet = LibDiamond.diamondStorage().selectorData[msg.sig].facet;
        if (facet == address(0)) revert IRouterErrors.FunctionNotFound(msg.sig);

        assembly ("memory-safe") {
            let pointer := mload(0x40)
            calldatacopy(pointer, 0, calldatasize())
            let result := delegatecall(gas(), facet, pointer, calldatasize(), 0, 0)
            returndatacopy(pointer, 0, returndatasize())
            switch result
            case 0 { revert(pointer, returndatasize()) }
            default { return(pointer, returndatasize()) }
        }
    }
}
