// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRouterErrors} from "../../src/diamond/interfaces/IRouterErrors.sol";
import {LibRegistration} from "../../src/diamond/libraries/LibRegistration.sol";
import {RegistrationStatus, SyncResult} from "../../src/diamond/shared/RouterTypes.sol";
import {MockERC20} from "../mocks/MockTokens.sol";
import {RouterFixture} from "./Fixture.sol";
import {MockStaticsDiamond} from "./mocks/MockStaticsSystem.sol";

contract DegradedTrackingTest is RouterFixture {
    MockERC20 internal token;

    function setUp() public override {
        super.setUp();
        token = _newToken();
        _giveAndRegister(1, alice);
        _giveAndRegister(2, bob);
        _deposit(token, 100 ether);
        _give(3, carol);
        _mature();
    }

    function test_ViewRevertStopsRegistrationButNotClaims() public {
        statics.setMode(MockStaticsDiamond.Mode.Revert);
        _assertDegraded();
    }

    function test_MalformedViewIsTreatedAsUnavailable() public {
        statics.setMode(MockStaticsDiamond.Mode.Malformed);
        _assertDegraded();
    }

    function test_GasExhaustingViewIsTreatedAsUnavailable() public {
        statics.setMode(MockStaticsDiamond.Mode.BurnGas);
        _assertDegraded();
    }

    function test_OversizedViewIsTreatedAsUnavailable() public {
        statics.setMode(MockStaticsDiamond.Mode.Oversized);
        _assertDegraded();
    }

    /// @dev The router checks the response size without copying it, so an oversized response costs no more than the
    /// view's own capped gas. Copying it would add about 70k on top.
    function test_OversizedViewCostsNoMoreThanTheGasCap() public {
        uint256 before = gasleft();
        router.registrationStatus(1);
        uint256 normal = before - gasleft();

        statics.setMode(MockStaticsDiamond.Mode.Oversized);
        before = gasleft();
        router.registrationStatus(1);
        uint256 oversized = before - gasleft();
        assertLt(oversized, normal + LibRegistration.STATICS_VIEW_GAS);
    }

    function test_ConsumerSwitchStopsRegistrationButNotClaims() public {
        registry.setActiveConsumer(address(0));
        assertFalse(router.transferTrackingAvailable());
        assertEq(router.eligibleAt(3), 0);
        vm.expectRevert(IRouterErrors.TransferTrackingUnavailable.selector);
        _register(3, carol);
        assertEq(_claim(1, token, alice), 50 ether);

        // Nonces freeze while Statics is not notified; owner changes are still caught.
        collection.transfer(2, carol);
        assertEq(uint8(router.syncOperator(2)), uint8(SyncResult.Forfeited));
    }

    function test_RegistrationResumesWhenTrackingReturns() public {
        statics.setMode(MockStaticsDiamond.Mode.Revert);
        vm.expectRevert(IRouterErrors.TransferTrackingUnavailable.selector);
        _register(3, carol);
        statics.setMode(MockStaticsDiamond.Mode.Normal);
        assertTrue(router.transferTrackingAvailable());
        _register(3, carol);
    }

    function test_NonceResetMakesEveryRegistrationStaleWithoutLosingValue() public {
        statics.setNonce(1, 0);
        statics.setNonce(2, 0);
        router.syncOperators(_ids(1, 2));
        assertEq(router.totalEffectiveWeight(), 0);
        (uint256 held,) = router.heldForfeiture(address(token));
        assertEq(held, 100 ether);
        assertEq(router.rewardBook(address(token)).liability, 100 ether);
    }

    function _assertDegraded() private {
        assertFalse(router.transferTrackingAvailable());
        assertEq(router.eligibleAt(3), 0);
        vm.expectRevert(IRouterErrors.TransferTrackingUnavailable.selector);
        _register(3, carol);

        assertEq(uint8(router.registrationStatus(1)), uint8(RegistrationStatus.Valid));
        assertEq(_claim(1, token, alice), 50 ether);

        collection.transfer(2, carol);
        assertEq(uint8(router.syncOperator(2)), uint8(SyncResult.Forfeited));
        _deposit(token, 10 ether);
        assertEq(_claim(1, token, alice), 60 ether);
    }
}
