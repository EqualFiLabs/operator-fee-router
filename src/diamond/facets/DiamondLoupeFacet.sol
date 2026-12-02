// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IDiamondLoupe} from "../interfaces/IDiamondLoupe.sol";
import {LibDiamond} from "../libraries/LibDiamond.sol";
import {Facet} from "../shared/RouterTypes.sol";

/// @notice EIP-2535 loupe and ERC-165.
contract DiamondLoupeFacet is IDiamondLoupe, IERC165 {
    function facets() external view returns (Facet[] memory result) {
        LibDiamond.DiamondStorage storage ds = LibDiamond.diamondStorage();
        uint256 facetCount = ds.facetAddresses.length;
        result = new Facet[](facetCount);
        for (uint256 i; i < facetCount; ++i) {
            address facet = ds.facetAddresses[i];
            result[i] = Facet(facet, ds.facetData[facet].selectors);
        }
    }

    function facetFunctionSelectors(address facet) external view returns (bytes4[] memory) {
        return LibDiamond.diamondStorage().facetData[facet].selectors;
    }

    function facetAddresses() external view returns (address[] memory) {
        return LibDiamond.diamondStorage().facetAddresses;
    }

    function facetAddress(bytes4 selector) external view returns (address) {
        return LibDiamond.diamondStorage().selectorData[selector].facet;
    }

    function supportsInterface(bytes4 interfaceId) external view returns (bool) {
        return LibDiamond.diamondStorage().supportedInterfaces[interfaceId];
    }
}
