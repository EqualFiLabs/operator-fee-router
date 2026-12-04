// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IDiamondCut} from "../interfaces/IDiamondCut.sol";
import {IDiamondLoupe} from "../interfaces/IDiamondLoupe.sol";
import {IRouterErrors} from "../interfaces/IRouterErrors.sol";
import {IRouterGovernance} from "../interfaces/IRouterGovernance.sol";
import {FacetCut, FacetCutAction} from "../shared/RouterTypes.sol";

/// @notice EIP-2535 selector routing, authority and the permanent cut-disable latch.
library LibDiamond {
    /// @dev keccak256(abi.encode(uint256(keccak256("equalfi.operatorFeeRouter.diamond")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant DIAMOND_STORAGE_SLOT = 0x71815ae865c73bd8d2569dc2e9d054c8c6b1b8d4778779d56a9da145af2ced00;

    struct SelectorData {
        address facet;
        uint96 selectorPosition;
    }

    struct FacetData {
        bytes4[] selectors;
        uint256 facetPosition;
    }

    /// @custom:storage-location erc7201:equalfi.operatorFeeRouter.diamond
    struct DiamondStorage {
        mapping(bytes4 selector => SelectorData data) selectorData;
        mapping(address facet => FacetData data) facetData;
        address[] facetAddresses;
        mapping(bytes4 interfaceId => bool supported) supportedInterfaces;
        address authority;
        address pendingAuthority;
        bool cutsDisabled;
        // Append-only below this line.
    }

    function diamondStorage() internal pure returns (DiamondStorage storage ds) {
        bytes32 slot = DIAMOND_STORAGE_SLOT;
        assembly ("memory-safe") {
            ds.slot := slot
        }
    }

    function initializeAuthority(address authority_) internal {
        if (authority_ == address(0)) revert IRouterErrors.ZeroAddress();
        diamondStorage().authority = authority_;
    }

    function authority() internal view returns (address) {
        return diamondStorage().authority;
    }

    function enforceAuthority() internal view {
        if (msg.sender != diamondStorage().authority) revert IRouterErrors.Unauthorized(msg.sender);
    }

    function cutsDisabled() internal view returns (bool) {
        return diamondStorage().cutsDisabled;
    }

    function disableCuts() internal {
        DiamondStorage storage ds = diamondStorage();
        if (ds.cutsDisabled) revert IRouterErrors.AlreadyFinalized();
        ds.cutsDisabled = true;
    }

    /// @dev Checks the finalization latch here rather than in `DiamondCutFacet`, so a facet installed before
    /// finalization cannot change routing through this library afterwards. A facet that writes this storage directly
    /// is out of its reach; the facet set is verified against the release build before `finalize()` executes.
    function diamondCut(FacetCut[] memory cuts, address init, bytes memory initCalldata) internal {
        DiamondStorage storage ds = diamondStorage();
        if (ds.cutsDisabled) revert IRouterErrors.CutsDisabled();
        for (uint256 i; i < cuts.length; ++i) {
            bytes4[] memory selectors = cuts[i].functionSelectors;
            if (selectors.length == 0) revert IRouterErrors.EmptySelectors();
            FacetCutAction action = cuts[i].action;
            if (action == FacetCutAction.Add) {
                _add(ds, cuts[i].facetAddress, selectors);
            } else if (action == FacetCutAction.Replace) {
                _replace(ds, cuts[i].facetAddress, selectors);
            } else {
                _remove(ds, cuts[i].facetAddress, selectors);
            }
        }
        emit IDiamondCut.DiamondCut(cuts, init, initCalldata);
        _initialize(init, initCalldata);
    }

    function _add(DiamondStorage storage ds, address facet, bytes4[] memory selectors) private {
        _enforceFacet(facet);
        FacetData storage data = _facetDataFor(ds, facet);
        for (uint256 i; i < selectors.length; ++i) {
            bytes4 selector = selectors[i];
            if (ds.selectorData[selector].facet != address(0)) revert IRouterErrors.SelectorAlreadyExists(selector);
            ds.selectorData[selector] = SelectorData(facet, uint96(data.selectors.length));
            data.selectors.push(selector);
        }
    }

    function _replace(DiamondStorage storage ds, address facet, bytes4[] memory selectors) private {
        _enforceFacet(facet);
        for (uint256 i; i < selectors.length; ++i) {
            bytes4 selector = selectors[i];
            address oldFacet = ds.selectorData[selector].facet;
            if (oldFacet == address(0)) revert IRouterErrors.SelectorDoesNotExist(selector);
            if (oldFacet == facet) revert IRouterErrors.SelectorUnchanged(selector);
            _removeSelector(ds, oldFacet, selector);
            FacetData storage data = _facetDataFor(ds, facet);
            ds.selectorData[selector] = SelectorData(facet, uint96(data.selectors.length));
            data.selectors.push(selector);
        }
    }

    function _remove(DiamondStorage storage ds, address facet, bytes4[] memory selectors) private {
        if (facet != address(0)) revert IRouterErrors.RemoveFacetMustBeZero(facet);
        for (uint256 i; i < selectors.length; ++i) {
            bytes4 selector = selectors[i];
            if (_isRequiredSelector(selector)) revert IRouterErrors.SelectorRequired(selector);
            address oldFacet = ds.selectorData[selector].facet;
            if (oldFacet == address(0)) revert IRouterErrors.SelectorDoesNotExist(selector);
            _removeSelector(ds, oldFacet, selector);
            delete ds.selectorData[selector];
        }
    }

    /// @dev Registers `facet` in the facet list on first use. Must be re-read after any selector removal.
    function _facetDataFor(DiamondStorage storage ds, address facet) private returns (FacetData storage data) {
        data = ds.facetData[facet];
        if (data.selectors.length == 0) {
            data.facetPosition = ds.facetAddresses.length;
            ds.facetAddresses.push(facet);
        }
    }

    function _removeSelector(DiamondStorage storage ds, address facet, bytes4 selector) private {
        FacetData storage data = ds.facetData[facet];
        uint256 position = ds.selectorData[selector].selectorPosition;
        uint256 lastPosition = data.selectors.length - 1;
        if (position != lastPosition) {
            bytes4 moved = data.selectors[lastPosition];
            data.selectors[position] = moved;
            ds.selectorData[moved].selectorPosition = uint96(position);
        }
        data.selectors.pop();
        if (data.selectors.length != 0) return;

        uint256 facetPosition = data.facetPosition;
        uint256 lastFacetPosition = ds.facetAddresses.length - 1;
        if (facetPosition != lastFacetPosition) {
            address movedFacet = ds.facetAddresses[lastFacetPosition];
            ds.facetAddresses[facetPosition] = movedFacet;
            ds.facetData[movedFacet].facetPosition = facetPosition;
        }
        ds.facetAddresses.pop();
        delete ds.facetData[facet];
    }

    function _initialize(address init, bytes memory initCalldata) private {
        if (init == address(0)) {
            if (initCalldata.length != 0) revert IRouterErrors.UnexpectedInitializationData();
            return;
        }
        if (initCalldata.length == 0) revert IRouterErrors.EmptyInitializationData();
        _enforceHasCode(init);
        (bool success, bytes memory reason) = init.delegatecall(initCalldata);
        if (!success) revert IRouterErrors.InitializationFailed(reason);
    }

    /// @dev Routing a selector to the Diamond itself would make the fallback call itself until it runs out of gas.
    function _enforceFacet(address facet) private view {
        if (facet == address(this)) revert IRouterErrors.DiamondCannotBeFacet();
        _enforceHasCode(facet);
    }

    /// @dev Selectors that can be replaced but never removed. EIP-2535 requires the loupe and ERC-165 to stay
    /// callable, which keeps the interface IDs registered at initialization accurate. Removing `diamondCut` would
    /// stop upgrades without setting the latch, so `finalized()` would misreport the Diamond, and removing
    /// `finalize` would make finalization, and with it renouncing authority, impossible.
    function _isRequiredSelector(bytes4 selector) private pure returns (bool) {
        return selector == IDiamondLoupe.facets.selector || selector == IDiamondLoupe.facetFunctionSelectors.selector
            || selector == IDiamondLoupe.facetAddresses.selector || selector == IDiamondLoupe.facetAddress.selector
            || selector == IERC165.supportsInterface.selector || selector == IDiamondCut.diamondCut.selector
            || selector == IRouterGovernance.finalize.selector;
    }

    function _enforceHasCode(address target) private view {
        if (target == address(0)) revert IRouterErrors.ZeroAddress();
        if (target.code.length == 0) revert IRouterErrors.AddressHasNoCode(target);
    }
}
