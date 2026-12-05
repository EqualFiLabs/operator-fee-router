// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRouterErrors} from "../../src/diamond/interfaces/IRouterErrors.sol";
import {RegistrationStatus, SyncResult} from "../../src/diamond/shared/RouterTypes.sol";
import {MockERC20} from "../mocks/MockTokens.sol";
import {RouterFixture} from "./Fixture.sol";

/// @dev The only degraded state left: the registry's owner moves the consumer role away from the router, so its
/// nonces stop.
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

    function test_ConsumerMovedStopsRegistrationButNotClaims() public {
        registry.setActiveConsumer(address(0));
        assertFalse(router.transferTrackingAvailable());
        assertEq(router.eligibleAt(3), 0);
        vm.expectRevert(IRouterErrors.TransferTrackingUnavailable.selector);
        _register(3, carol);

        assertEq(uint8(router.registrationStatus(1)), uint8(RegistrationStatus.Valid));
        assertEq(_claim(1, token, alice), 50 ether);

        // Nonces freeze while the router is not notified; owner changes are still caught.
        collection.transfer(2, carol);
        assertEq(uint8(router.syncOperator(2)), uint8(SyncResult.Forfeited));
        _deposit(token, 10 ether);
        assertEq(_claim(1, token, alice), 60 ether);
    }

    function test_RoundTripWhileConsumerMovedDetectedThroughActivationReset() public {
        registry.activate(3, 2);
        _register(3, carol);
        registry.setActiveConsumer(address(0));
        collection.transfer(3, outsider);
        collection.transfer(3, carol);
        assertEq(uint8(router.registrationStatus(3)), uint8(RegistrationStatus.Stale));
    }

    function test_RoundTripWhileConsumerMovedWithoutActivationIsNotDetected() public {
        registry.setActiveConsumer(address(0));
        collection.transfer(1, carol);
        collection.transfer(1, alice);
        // Documented limitation: with no nonce and no tier to reset, only the owner check remains.
        assertEq(uint8(router.registrationStatus(1)), uint8(RegistrationStatus.Valid));
    }

    function test_RegistrationResumesAfterTheRouterIsConsumerAgain() public {
        registry.setActiveConsumer(address(0));
        vm.expectRevert(IRouterErrors.TransferTrackingUnavailable.selector);
        _register(3, carol);

        // Re-accepting restarts tracking, so every Operator matures again from that point.
        _acceptConsumer();
        assertEq(router.eligibleAt(3), uint64(block.timestamp) + MATURITY);
        vm.expectRevert(
            abi.encodeWithSelector(IRouterErrors.OperatorNotMature.selector, 3, uint64(block.timestamp) + MATURITY)
        );
        _register(3, carol);
        _mature();
        _register(3, carol);
    }
}
