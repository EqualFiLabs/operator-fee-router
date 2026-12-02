// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRouterErrors} from "../../src/diamond/interfaces/IRouterErrors.sol";
import {OperatorFeeRouterDiamond} from "../../src/diamond/OperatorFeeRouterDiamond.sol";
import {FacetCut, FacetCutAction} from "../../src/diamond/shared/RouterTypes.sol";
import {RouterFixture} from "./Fixture.sol";

contract SizedCollection {
    uint256 public immutable COLLECTION_SIZE;
    address public immutable vault;
    address public immutable activationRegistry;

    constructor(uint256 size, address vault_, address registry_) {
        COLLECTION_SIZE = size;
        vault = vault_;
        activationRegistry = registry_;
    }
}

contract FixedRegistry {
    address public immutable genesisCollection;

    constructor(address collection_) {
        genesisCollection = collection_;
    }
}

contract FixedStatics {
    address public immutable genesisCollection;
    address public immutable genesisRecoveryVault;

    constructor(address collection_, address vault_) {
        genesisCollection = collection_;
        genesisRecoveryVault = vault_;
    }
}

contract InitializationTest is RouterFixture {
    function test_RecordsDependenciesAndDefaults() public view {
        assertEq(router.operatorCollection(), address(collection));
        assertEq(router.activationRegistry(), address(registry));
        assertEq(router.operatorVault(), address(vault));
        assertEq(router.staticsDiamond(), address(statics));
        assertEq(router.maturityDelay(), 6 hours);
        assertTrue(router.bootstrapFinalized());
        assertEq(router.totalEffectiveWeight(), 0);
        assertEq(router.authority(), address(authority));
        assertFalse(router.finalized());
    }

    function test_RejectsZeroAndCodelessDependencies() public {
        _expectInitRevert(
            address(0),
            address(registry),
            address(vault),
            address(statics),
            abi.encodeWithSelector(IRouterErrors.ZeroAddress.selector)
        );
        _expectInitRevert(
            address(collection),
            outsider,
            address(vault),
            address(statics),
            abi.encodeWithSelector(IRouterErrors.AddressHasNoCode.selector, outsider)
        );
        _expectInitRevert(
            address(collection),
            address(registry),
            outsider,
            address(statics),
            abi.encodeWithSelector(IRouterErrors.AddressHasNoCode.selector, outsider)
        );
        _expectInitRevert(
            address(collection),
            address(registry),
            address(vault),
            outsider,
            abi.encodeWithSelector(IRouterErrors.AddressHasNoCode.selector, outsider)
        );
    }

    function test_RejectsInconsistentCollection() public {
        SizedCollection wrongSize = new SizedCollection(5_554, address(vault), address(registry));
        _expectInitRevert(
            address(wrongSize),
            address(registry),
            address(vault),
            address(statics),
            abi.encodeWithSelector(IRouterErrors.InvalidCollectionSize.selector, 5_554)
        );

        SizedCollection wrongVault = new SizedCollection(5_555, outsider, address(registry));
        _expectInitRevert(
            address(wrongVault),
            address(registry),
            address(vault),
            address(statics),
            abi.encodeWithSelector(IRouterErrors.InvalidCollectionVault.selector, address(vault), outsider)
        );

        SizedCollection wrongRegistry = new SizedCollection(5_555, address(vault), outsider);
        _expectInitRevert(
            address(wrongRegistry),
            address(registry),
            address(vault),
            address(statics),
            abi.encodeWithSelector(IRouterErrors.InvalidCollectionRegistry.selector, address(registry), outsider)
        );
    }

    function test_RejectsInconsistentRegistryAndStatics() public {
        FixedRegistry foreignRegistry = new FixedRegistry(outsider);
        SizedCollection pointing = new SizedCollection(5_555, address(vault), address(foreignRegistry));
        _expectInitRevert(
            address(pointing),
            address(foreignRegistry),
            address(vault),
            address(statics),
            abi.encodeWithSelector(IRouterErrors.InvalidRegistryCollection.selector, address(pointing), outsider)
        );

        FixedStatics foreignCollection = new FixedStatics(outsider, address(vault));
        _expectInitRevert(
            address(collection),
            address(registry),
            address(vault),
            address(foreignCollection),
            abi.encodeWithSelector(IRouterErrors.InvalidStaticsCollection.selector, address(collection), outsider)
        );

        FixedStatics foreignVault = new FixedStatics(address(collection), outsider);
        _expectInitRevert(
            address(collection),
            address(registry),
            address(vault),
            address(foreignVault),
            abi.encodeWithSelector(IRouterErrors.InvalidStaticsVault.selector, address(vault), outsider)
        );
    }

    function test_RejectsZeroAuthority() public {
        FacetCut[] memory cuts = _cuts(_deployFacets());
        bytes memory data = _initCalldata(address(collection), address(registry), address(vault), address(statics));
        vm.expectRevert(IRouterErrors.ZeroAddress.selector);
        new OperatorFeeRouterDiamond(address(0), cuts, address(initializer), data);
    }

    function test_InitializationCannotRunTwice() public {
        bytes memory data = _initCalldata(address(collection), address(registry), address(vault), address(statics));
        FacetCut[] memory cuts = new FacetCut[](1);
        bytes4[] memory selectors = new bytes4[](1);
        selectors[0] = bytes4(keccak256("unused()"));
        cuts[0] = FacetCut(facets.views, FacetCutAction.Add, selectors);
        vm.expectRevert(
            abi.encodeWithSelector(
                IRouterErrors.InitializationFailed.selector,
                abi.encodeWithSelector(IRouterErrors.AlreadyInitialized.selector)
            )
        );
        vm.prank(address(authority));
        router.diamondCut(cuts, address(initializer), data);
    }

    function test_InitializerSelectorIsNotExposed() public {
        bytes memory data = _initCalldata(address(collection), address(registry), address(vault), address(statics));
        (bool ok,) = address(router).call(data);
        assertFalse(ok);
    }

    function _expectInitRevert(
        address collection_,
        address registry_,
        address vault_,
        address statics_,
        bytes memory reason
    ) private {
        FacetCut[] memory cuts = _cuts(_deployFacets());
        bytes memory data = _initCalldata(collection_, registry_, vault_, statics_);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InitializationFailed.selector, reason));
        new OperatorFeeRouterDiamond(address(authority), cuts, address(initializer), data);
    }
}
