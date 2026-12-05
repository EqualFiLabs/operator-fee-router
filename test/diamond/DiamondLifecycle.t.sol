// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {DiamondCutFacet} from "../../src/diamond/facets/DiamondCutFacet.sol";
import {DiamondLoupeFacet} from "../../src/diamond/facets/DiamondLoupeFacet.sol";
import {GovernanceFacet} from "../../src/diamond/facets/GovernanceFacet.sol";
import {IDiamondCut} from "../../src/diamond/interfaces/IDiamondCut.sol";
import {IDiamondLoupe} from "../../src/diamond/interfaces/IDiamondLoupe.sol";
import {IRouterErrors} from "../../src/diamond/interfaces/IRouterErrors.sol";
import {IRouterEvents} from "../../src/diamond/interfaces/IRouterEvents.sol";
import {LibDiamond} from "../../src/diamond/libraries/LibDiamond.sol";
import {RouterSelectors} from "../../src/diamond/libraries/RouterSelectors.sol";
import {Facet, FacetCut, FacetCutAction} from "../../src/diamond/shared/RouterTypes.sol";
import {MockERC20} from "../mocks/MockTokens.sol";
import {RouterFixture} from "./Fixture.sol";

contract ExtraFacet {
    function extraValue() external pure returns (uint256) {
        return 1;
    }
}

contract ReplacementFacet {
    function extraValue() external pure returns (uint256) {
        return 2;
    }
}

/// @dev Reaches the cut logic without going through `DiamondCutFacet`.
contract LibraryCutFacet {
    function libraryCut(FacetCut[] calldata cuts) external {
        LibDiamond.diamondCut(cuts, address(0), "");
    }
}

contract DiamondLifecycleTest is RouterFixture {
    bytes4 internal constant EXTRA = ExtraFacet.extraValue.selector;

    function test_ConstructorInstallsEveryFacetSelector() public view {
        Facet[] memory installed = router.facets();
        assertEq(installed.length, 7);
        _assertSelectors(facets.cut, RouterSelectors.diamondCut());
        _assertSelectors(facets.loupe, RouterSelectors.diamondLoupe());
        _assertSelectors(facets.governance, RouterSelectors.governance());
        _assertSelectors(facets.assets, RouterSelectors.rewardAssets());
        _assertSelectors(facets.deposits, RouterSelectors.rewardDeposits());
        _assertSelectors(facets.operators, RouterSelectors.operators());
        _assertSelectors(facets.views, RouterSelectors.views());
        assertEq(router.facetAddresses().length, 7);
    }

    function test_SupportsDiamondInterfaces() public view {
        assertTrue(router.supportsInterface(type(IERC165).interfaceId));
        assertTrue(router.supportsInterface(type(IDiamondCut).interfaceId));
        assertTrue(router.supportsInterface(type(IDiamondLoupe).interfaceId));
        assertFalse(router.supportsInterface(0xffffffff));
    }

    function test_RejectsUnknownSelectorsAndNativeAsset() public {
        (bool ok, bytes memory result) = address(router).call(abi.encodeWithSelector(EXTRA));
        assertFalse(ok);
        assertEq(result, abi.encodeWithSelector(IRouterErrors.FunctionNotFound.selector, EXTRA));

        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (ok, result) = address(router).call{value: 1}("");
        assertFalse(ok);
        assertEq(result, abi.encodeWithSelector(IRouterErrors.NativeAssetUnsupported.selector));

        vm.prank(alice);
        (ok, result) = address(router).call{value: 1}(abi.encodeCall(router.totalEffectiveWeight, ()));
        assertFalse(ok);
        assertEq(result, abi.encodeWithSelector(IRouterErrors.NativeAssetUnsupported.selector));
    }

    function test_OnlyAuthorityCanCut() public {
        FacetCut[] memory cuts = _extraCut(address(new ExtraFacet()), FacetCutAction.Add);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, outsider));
        vm.prank(outsider);
        router.diamondCut(cuts, address(0), "");
    }

    function test_AuthorityCanAddReplaceAndRemove() public {
        address extra = address(new ExtraFacet());
        vm.expectEmit(address(router));
        emit IDiamondCut.DiamondCut(_extraCut(extra, FacetCutAction.Add), address(0), "");
        vm.prank(address(authority));
        router.diamondCut(_extraCut(extra, FacetCutAction.Add), address(0), "");
        assertEq(ExtraFacet(address(router)).extraValue(), 1);

        address replacement = address(new ReplacementFacet());
        vm.prank(address(authority));
        router.diamondCut(_extraCut(replacement, FacetCutAction.Replace), address(0), "");
        assertEq(ExtraFacet(address(router)).extraValue(), 2);
        assertEq(router.facetAddress(EXTRA), replacement);
        assertEq(router.facetAddresses().length, 8);

        vm.prank(address(authority));
        router.diamondCut(_extraCut(address(0), FacetCutAction.Remove), address(0), "");
        assertEq(router.facetAddress(EXTRA), address(0));
        assertEq(router.facetAddresses().length, 7);
    }

    function test_CutValidation() public {
        address extra = address(new ExtraFacet());
        vm.startPrank(address(authority));
        FacetCut[] memory cuts = _extraCut(extra, FacetCutAction.Add);
        cuts[0].functionSelectors = new bytes4[](0);
        vm.expectRevert(IRouterErrors.EmptySelectors.selector);
        router.diamondCut(cuts, address(0), "");

        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.AddressHasNoCode.selector, outsider));
        router.diamondCut(_extraCut(outsider, FacetCutAction.Add), address(0), "");

        bytes4 existing = router.totalEffectiveWeight.selector;
        cuts = _extraCut(extra, FacetCutAction.Add);
        cuts[0].functionSelectors[0] = existing;
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.SelectorAlreadyExists.selector, existing));
        router.diamondCut(cuts, address(0), "");

        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.SelectorDoesNotExist.selector, EXTRA));
        router.diamondCut(_extraCut(extra, FacetCutAction.Replace), address(0), "");

        cuts = _extraCut(facets.deposits, FacetCutAction.Replace);
        cuts[0].functionSelectors[0] = existing;
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.SelectorUnchanged.selector, existing));
        router.diamondCut(cuts, address(0), "");

        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.RemoveFacetMustBeZero.selector, extra));
        router.diamondCut(_extraCut(extra, FacetCutAction.Remove), address(0), "");

        vm.expectRevert(IRouterErrors.UnexpectedInitializationData.selector);
        router.diamondCut(_extraCut(extra, FacetCutAction.Add), address(0), hex"01");

        vm.expectRevert(IRouterErrors.EmptyInitializationData.selector);
        router.diamondCut(_extraCut(extra, FacetCutAction.Add), address(initializer), "");
        vm.stopPrank();
    }

    function test_DiamondCannotBeItsOwnFacet() public {
        vm.startPrank(address(authority));
        vm.expectRevert(IRouterErrors.DiamondCannotBeFacet.selector);
        router.diamondCut(_extraCut(address(router), FacetCutAction.Add), address(0), "");

        FacetCut[] memory cuts = _extraCut(address(router), FacetCutAction.Replace);
        cuts[0].functionSelectors[0] = IDiamondCut.diamondCut.selector;
        vm.expectRevert(IRouterErrors.DiamondCannotBeFacet.selector);
        router.diamondCut(cuts, address(0), "");
        vm.stopPrank();

        // Cuts still work afterwards.
        address extra = address(new ExtraFacet());
        vm.prank(address(authority));
        router.diamondCut(_extraCut(extra, FacetCutAction.Add), address(0), "");
        assertEq(ExtraFacet(address(router)).extraValue(), 1);
    }

    function test_LoupeCanBeReplacedButNotRemoved() public {
        bytes4[] memory loupe = RouterSelectors.diamondLoupe();
        for (uint256 i; i < loupe.length; ++i) {
            FacetCut[] memory cuts = _extraCut(address(0), FacetCutAction.Remove);
            cuts[0].functionSelectors[0] = loupe[i];
            vm.expectRevert(abi.encodeWithSelector(IRouterErrors.SelectorRequired.selector, loupe[i]));
            vm.prank(address(authority));
            router.diamondCut(cuts, address(0), "");
        }
        assertTrue(router.supportsInterface(type(IDiamondLoupe).interfaceId));

        address replacement = address(new DiamondLoupeFacet());
        FacetCut[] memory replace = new FacetCut[](1);
        replace[0] = FacetCut(replacement, FacetCutAction.Replace, loupe);
        vm.prank(address(authority));
        router.diamondCut(replace, address(0), "");
        assertEq(router.facetAddress(IDiamondLoupe.facets.selector), replacement);
        assertTrue(router.supportsInterface(type(IDiamondLoupe).interfaceId));
    }

    function test_CutAndFinalizeCanBeReplacedButNotRemoved() public {
        bytes4[2] memory required = [IDiamondCut.diamondCut.selector, router.finalize.selector];
        for (uint256 i; i < required.length; ++i) {
            FacetCut[] memory cuts = _extraCut(address(0), FacetCutAction.Remove);
            cuts[0].functionSelectors[0] = required[i];
            vm.expectRevert(abi.encodeWithSelector(IRouterErrors.SelectorRequired.selector, required[i]));
            vm.prank(address(authority));
            router.diamondCut(cuts, address(0), "");
        }
        assertEq(router.facetAddress(IDiamondCut.diamondCut.selector), facets.cut);
        assertEq(router.facetAddress(router.finalize.selector), facets.governance);

        address cutFacet = address(new DiamondCutFacet());
        address governanceFacet = address(new GovernanceFacet());
        bytes4[] memory finalizeOnly = new bytes4[](1);
        finalizeOnly[0] = router.finalize.selector;
        FacetCut[] memory replace = new FacetCut[](2);
        replace[0] = FacetCut(cutFacet, FacetCutAction.Replace, RouterSelectors.diamondCut());
        replace[1] = FacetCut(governanceFacet, FacetCutAction.Replace, finalizeOnly);
        vm.prank(address(authority));
        router.diamondCut(replace, address(0), "");
        assertEq(router.facetAddress(IDiamondCut.diamondCut.selector), cutFacet);
        assertEq(router.facetAddress(router.finalize.selector), governanceFacet);

        // Both replacements still work.
        FacetCut[] memory add = _extraCut(address(new ExtraFacet()), FacetCutAction.Add);
        vm.prank(address(authority));
        router.diamondCut(add, address(0), "");
        assertEq(ExtraFacet(address(router)).extraValue(), 1);
        vm.prank(address(authority));
        router.finalize();
        assertTrue(router.finalized());
    }

    function test_FinalizeAlsoStopsCutsThroughTheLibrary() public {
        bytes4[] memory selectors = new bytes4[](1);
        selectors[0] = LibraryCutFacet.libraryCut.selector;
        FacetCut[] memory install = new FacetCut[](1);
        install[0] = FacetCut(address(new LibraryCutFacet()), FacetCutAction.Add, selectors);
        vm.prank(address(authority));
        router.diamondCut(install, address(0), "");

        // Before finalization the second path changes routing like any cut.
        LibraryCutFacet(address(router)).libraryCut(_extraCut(address(new ExtraFacet()), FacetCutAction.Add));
        assertEq(ExtraFacet(address(router)).extraValue(), 1);

        vm.prank(address(authority));
        router.finalize();
        FacetCut[] memory replace = _extraCut(address(new ReplacementFacet()), FacetCutAction.Replace);
        vm.expectRevert(IRouterErrors.CutsDisabled.selector);
        LibraryCutFacet(address(router)).libraryCut(replace);
        assertEq(ExtraFacet(address(router)).extraValue(), 1);
    }

    function test_FinalizeDisablesCutsPermanently() public {
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, outsider));
        vm.prank(outsider);
        router.finalize();

        assertFalse(router.finalized());
        vm.expectEmit(address(router));
        emit IRouterEvents.RouterFinalized();
        vm.prank(address(authority));
        router.finalize();
        assertTrue(router.finalized());

        FacetCut[] memory cuts = _extraCut(address(new ExtraFacet()), FacetCutAction.Add);
        vm.startPrank(address(authority));
        vm.expectRevert(IRouterErrors.CutsDisabled.selector);
        router.diamondCut(cuts, address(0), "");
        vm.expectRevert(IRouterErrors.AlreadyFinalized.selector);
        router.finalize();
        vm.stopPrank();
    }

    function test_FinalizeChangesNothingButTheLatch() public {
        MockERC20 token = _newToken();
        _giveAndRegister(1, alice);
        _deposit(token, 100 ether);
        Facet[] memory beforeFacets = router.facets();
        uint256 weightBefore = router.totalEffectiveWeight();
        uint256 indexBefore = router.rewardBook(address(token)).indexRay;
        uint256 pendingBefore = router.pendingOperatorRewards(1, address(token));

        vm.prank(address(authority));
        router.finalize();

        Facet[] memory afterFacets = router.facets();
        assertEq(abi.encode(afterFacets), abi.encode(beforeFacets));
        assertEq(router.totalEffectiveWeight(), weightBefore);
        assertEq(router.rewardBook(address(token)).indexRay, indexBefore);
        assertEq(router.pendingOperatorRewards(1, address(token)), pendingBefore);
        assertEq(token.balanceOf(address(router)), 100 ether);
        assertEq(router.authority(), address(authority));
    }

    function test_ConfigurationPowersSurviveFinalization() public {
        vm.startPrank(address(authority));
        router.finalize();
        MockERC20 token = new MockERC20("Late", "LATE");
        router.registerRewardAsset(address(token));
        router.setRewardAssetEnabled(address(token), false);
        router.setMaturityDelay(2 hours);
        router.deregisterRewardAsset(address(token));
        router.nominateAuthority(alice);
        vm.stopPrank();
        vm.prank(alice);
        router.acceptAuthority();
        assertEq(router.authority(), alice);
        assertEq(router.maturityDelay(), 2 hours);
        assertTrue(router.isRewardAssetDeregistered(address(token)));
    }

    function test_AuthorityHandover() public {
        vm.startPrank(address(authority));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidAuthority.selector, address(0)));
        router.nominateAuthority(address(0));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidAuthority.selector, address(router)));
        router.nominateAuthority(address(router));
        vm.expectRevert(IRouterErrors.NoPendingAuthority.selector);
        router.cancelAuthorityTransfer();

        router.nominateAuthority(alice);
        assertEq(router.pendingAuthority(), alice);
        router.cancelAuthorityTransfer();
        assertEq(router.pendingAuthority(), address(0));
        router.nominateAuthority(bob);
        vm.stopPrank();

        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.NotPendingAuthority.selector, alice));
        vm.prank(alice);
        router.acceptAuthority();

        vm.expectEmit(address(router));
        emit IRouterEvents.AuthorityTransferred(address(authority), bob);
        vm.prank(bob);
        router.acceptAuthority();
        assertEq(router.authority(), bob);
        assertEq(router.pendingAuthority(), address(0));

        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, address(authority)));
        vm.prank(address(authority));
        router.finalize();
    }

    function test_RenounceOnlyAfterFinalization() public {
        vm.startPrank(address(authority));
        vm.expectRevert(IRouterErrors.NotFinalized.selector);
        router.renounceAuthority();
        router.nominateAuthority(alice);
        router.finalize();
        router.renounceAuthority();
        vm.stopPrank();

        assertEq(router.authority(), address(0));
        assertEq(router.pendingAuthority(), address(0));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.NotPendingAuthority.selector, alice));
        vm.prank(alice);
        router.acceptAuthority();
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, address(authority)));
        vm.prank(address(authority));
        router.setMaturityDelay(2 hours);
    }

    function test_MaturityDelayBounds() public {
        assertEq(router.maturityDelay(), 6 hours);
        vm.startPrank(address(authority));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidMaturityDelay.selector, uint64(1 hours - 1)));
        router.setMaturityDelay(1 hours - 1);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidMaturityDelay.selector, uint64(14 days + 1)));
        router.setMaturityDelay(14 days + 1);
        vm.expectEmit(address(router));
        emit IRouterEvents.MaturityDelayUpdated(6 hours, 1 hours);
        router.setMaturityDelay(1 hours);
        router.setMaturityDelay(14 days);
        vm.stopPrank();
        assertEq(router.maturityDelay(), 14 days);

        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, outsider));
        vm.prank(outsider);
        router.setMaturityDelay(2 hours);
    }

    function _extraCut(address facet, FacetCutAction action) private pure returns (FacetCut[] memory cuts) {
        bytes4[] memory selectors = new bytes4[](1);
        selectors[0] = EXTRA;
        cuts = new FacetCut[](1);
        cuts[0] = FacetCut(facet, action, selectors);
    }

    function _assertSelectors(address facet, bytes4[] memory expected) private view {
        bytes4[] memory actual = router.facetFunctionSelectors(facet);
        assertEq(actual.length, expected.length);
        for (uint256 i; i < expected.length; ++i) {
            assertEq(actual[i], expected[i]);
            assertEq(router.facetAddress(expected[i]), facet);
        }
    }
}

/// @dev Fails when a function is added to the public interface without being routed to a facet.
contract SelectorCoverageTest is RouterFixture {
    function test_EveryInterfaceFunctionIsRouted() public view {
        string memory artifact = vm.readFile(
            string.concat(vm.projectRoot(), "/out/IOperatorFeeRouterDiamond.sol/IOperatorFeeRouterDiamond.json")
        );
        string[] memory signatures = vm.parseJsonKeys(artifact, ".methodIdentifiers");
        assertEq(signatures.length, 61);
        uint256 routed;
        for (uint256 i; i < signatures.length; ++i) {
            bytes4 selector = bytes4(keccak256(bytes(signatures[i])));
            assertTrue(router.facetAddress(selector) != address(0), signatures[i]);
            ++routed;
        }
        uint256 installed;
        address[] memory facetList = router.facetAddresses();
        for (uint256 i; i < facetList.length; ++i) {
            installed += router.facetFunctionSelectors(facetList[i]).length;
        }
        assertEq(installed, routed, "no selector is routed outside the interface");
    }
}
