// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRouterEvents} from "../../src/diamond/interfaces/IRouterEvents.sol";
import {RegistrationStatus, SyncResult} from "../../src/diamond/shared/RouterTypes.sol";
import {MockERC20} from "../mocks/MockTokens.sol";
import {RouterFixture} from "./Fixture.sol";
import {MockStaticsDiamond} from "./mocks/MockStaticsSystem.sol";

contract ValidityTest is RouterFixture {
    MockERC20 internal token;

    function setUp() public override {
        super.setUp();
        token = _newToken();
        _giveAndRegister(1, alice);
        _giveAndRegister(2, bob);
    }

    function test_SaleForfeitsToRemainingWeight() public {
        _deposit(token, 100 ether);
        collection.transfer(1, carol);
        assertEq(uint8(router.registrationStatus(1)), uint8(RegistrationStatus.Stale));
        assertEq(router.pendingOperatorRewards(1, address(token)), 0, "stale reports zero");

        vm.expectEmit(address(router));
        emit IRouterEvents.OperatorRewardsForfeited(1, address(token), 50 ether, 0);
        assertEq(uint8(router.syncOperator(1)), uint8(SyncResult.Forfeited));
        assertEq(router.pendingOperatorRewards(2, address(token)), 100 ether);
        assertEq(router.totalEffectiveWeight(), 10_000);
        assertEq(uint8(router.registrationStatus(1)), uint8(RegistrationStatus.None));
        assertEq(router.rewardBook(address(token)).liability, 100 ether);
        assertEq(router.rewardBook(address(token)).totalForfeited, 50 ether);
    }

    function test_StaleWeightDilutesUntilProcessedThenRedistributes() public {
        collection.transfer(1, carol);
        _deposit(token, 100 ether);
        assertEq(router.pendingOperatorRewards(2, address(token)), 50 ether);
        router.syncOperator(1);
        assertEq(router.pendingOperatorRewards(2, address(token)), 100 ether);
    }

    function test_RoundTripDetectedByNonce() public {
        _deposit(token, 100 ether);
        collection.transfer(1, carol);
        collection.transfer(1, alice);
        assertEq(uint8(router.registrationStatus(1)), uint8(RegistrationStatus.Stale));
        router.syncOperator(1);
        assertEq(router.pendingOperatorRewards(2, address(token)), 100 ether);
    }

    function test_RoundTripWhileTrackingDownDetectedThroughActivationReset() public {
        _give(3, carol);
        registry.activate(3, 2);
        _mature();
        _register(3, carol);
        statics.setMode(MockStaticsDiamond.Mode.Revert);
        collection.transfer(3, outsider);
        collection.transfer(3, carol);
        assertEq(uint8(router.registrationStatus(3)), uint8(RegistrationStatus.Stale));
    }

    function test_RoundTripWhileTrackingDownWithoutActivationIsNotDetected() public {
        statics.setMode(MockStaticsDiamond.Mode.Revert);
        collection.transfer(1, carol);
        collection.transfer(1, alice);
        // Documented limitation: with the nonce unreadable and no tier to reset, only the owner check remains.
        assertEq(uint8(router.registrationStatus(1)), uint8(RegistrationStatus.Valid));
        statics.setMode(MockStaticsDiamond.Mode.Normal);
        assertEq(uint8(router.registrationStatus(1)), uint8(RegistrationStatus.Stale));
    }

    function test_RecoveryToVaultForfeits() public {
        _deposit(token, 100 ether);
        collection.transfer(1, address(vault));
        assertEq(uint8(router.syncOperator(1)), uint8(SyncResult.Forfeited));
        assertEq(router.pendingOperatorRewards(2, address(token)), 100 ether);
    }

    function test_TierUpgradeSettlesAtOldWeightFirst() public {
        _deposit(token, 100 ether);
        registry.activate(1, 1);
        _deposit(token, 100 ether);
        assertEq(router.pendingOperatorRewards(1, address(token)), 100 ether, "stored weight until synced");

        vm.expectEmit(address(router));
        emit IRouterEvents.OperatorWeightChanged(1, 10_000, 10_500, 20_500);
        assertEq(uint8(router.syncOperator(1)), uint8(SyncResult.Upgraded));
        assertEq(router.pendingOperatorRewards(1, address(token)), 100 ether);
        _deposit(token, 205 ether);
        assertEq(router.pendingOperatorRewards(1, address(token)), 205 ether);
        assertEq(router.pendingOperatorRewards(2, address(token)), 200 ether);
        assertEq(uint8(router.syncOperator(1)), uint8(SyncResult.Unchanged));
    }

    function test_MultiplierBelowStoredWeightIsStale() public {
        _give(3, carol);
        registry.activate(3, 3);
        _mature();
        _register(3, carol);
        registry.setMultiplierOverride(3, 10_500);
        assertEq(uint8(router.registrationStatus(3)), uint8(RegistrationStatus.Stale));
        assertEq(uint8(router.syncOperator(3)), uint8(SyncResult.Forfeited));
    }

    function test_ForfeitedOperatorNeverSharesItsOwnForfeiture() public {
        _deposit(token, 100 ether);
        collection.transfer(1, carol);
        _mature();
        _register(1, carol);
        assertEq(router.pendingOperatorRewards(1, address(token)), 0);
        assertEq(router.pendingOperatorRewards(2, address(token)), 100 ether);
    }

    function test_KeeperBatchSync() public {
        _give(3, carol);
        _mature();
        _register(3, carol);
        collection.transfer(1, outsider);
        registry.activate(3, 1);

        uint256[] memory ids = new uint256[](4);
        ids[0] = 1;
        ids[1] = 2;
        ids[2] = 4;
        ids[3] = 3;
        vm.prank(outsider);
        SyncResult[] memory results = router.syncOperators(ids);
        assertEq(uint8(results[0]), uint8(SyncResult.Forfeited));
        assertEq(uint8(results[1]), uint8(SyncResult.Unchanged));
        assertEq(uint8(results[2]), uint8(SyncResult.NotRegistered));
        assertEq(uint8(results[3]), uint8(SyncResult.Upgraded));
        assertEq(router.totalEffectiveWeight(), 20_500);
    }

    function test_EveryRegistrationForfeitedHoldsValue() public {
        _deposit(token, 100 ether);
        collection.transfer(1, carol);
        collection.transfer(2, carol);
        router.syncOperators(_ids(1, 2));
        assertEq(router.totalEffectiveWeight(), 0);
        (uint256 held, uint256 heldRemainder) = router.heldForfeiture(address(token));
        assertEq(held, 100 ether);
        assertEq(heldRemainder, 0);
        assertEq(router.rewardBook(address(token)).liability, 100 ether);
    }
}
