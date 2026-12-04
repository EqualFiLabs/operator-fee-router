// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRouterErrors} from "../../src/diamond/interfaces/IRouterErrors.sol";
import {OperatorFeeRouterDiamond} from "../../src/diamond/OperatorFeeRouterDiamond.sol";
import {FacetCut, FacetCutAction} from "../../src/diamond/shared/RouterTypes.sol";
import {RouterFixture} from "./Fixture.sol";

contract InitializationTest is RouterFixture {
    function test_ReadsDependenciesFromTheCollectionAndFeeReceiver() public view {
        assertEq(router.operatorCollection(), address(collection));
        assertEq(router.activationRegistry(), address(registry));
        assertEq(router.operatorVault(), address(vault));
        assertEq(router.feeReceiver(), address(feeReceiver));
        assertEq(router.genesisRecoveryVault(), address(vault));
        assertEq(router.genesisRecoveryAsset(), address(staticsToken));
        assertEq(router.genesisTreasury(), treasury);
        assertEq(router.genesisRewardShareBps(), SHARE_BPS);
        assertEq(router.maturityDelay(), 6 hours);
        assertTrue(router.bootstrapFinalized());
        assertEq(router.totalEffectiveWeight(), 0);
        assertEq(router.authority(), address(authority));
        assertFalse(router.finalized());
    }

    function test_RejectsZeroTreasuryAndOversizedShare() public {
        _expectInitRevert(
            _initCalldata(address(collection), address(feeReceiver), address(0), SHARE_BPS),
            abi.encodeWithSelector(IRouterErrors.ZeroAddress.selector)
        );
        _expectInitRevert(
            _initCalldata(address(collection), address(feeReceiver), treasury, 10_001),
            abi.encodeWithSelector(IRouterErrors.InvalidRewardShare.selector, 10_001)
        );
    }

    function test_RejectsTheRouterAsTreasury() public {
        FacetCut[] memory cuts = _cuts(_deployFacets());
        address predicted = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        bytes memory data = _initCalldata(address(collection), address(feeReceiver), predicted, SHARE_BPS);
        vm.expectRevert(
            abi.encodeWithSelector(
                IRouterErrors.InitializationFailed.selector,
                abi.encodeWithSelector(IRouterErrors.InvalidReceiver.selector, predicted)
            )
        );
        new OperatorFeeRouterDiamond(address(authority), cuts, address(initializer), data);
    }

    function test_RejectsZeroAuthority() public {
        FacetCut[] memory cuts = _cuts(_deployFacets());
        bytes memory data = _initCalldata(address(collection), address(feeReceiver), treasury, SHARE_BPS);
        vm.expectRevert(IRouterErrors.ZeroAddress.selector);
        new OperatorFeeRouterDiamond(address(0), cuts, address(initializer), data);
    }

    function test_InitializationCannotRunTwice() public {
        bytes memory data = _initCalldata(address(collection), address(feeReceiver), treasury, SHARE_BPS);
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
        bytes memory data = _initCalldata(address(collection), address(feeReceiver), treasury, SHARE_BPS);
        (bool ok,) = address(router).call(data);
        assertFalse(ok);
    }

    function _expectInitRevert(bytes memory data, bytes memory reason) private {
        FacetCut[] memory cuts = _cuts(_deployFacets());
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InitializationFailed.selector, reason));
        new OperatorFeeRouterDiamond(address(authority), cuts, address(initializer), data);
    }
}
