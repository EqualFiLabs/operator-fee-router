// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRouterErrors} from "../../src/diamond/interfaces/IRouterErrors.sol";
import {IRouterEvents} from "../../src/diamond/interfaces/IRouterEvents.sol";
import {RegistrationStatus} from "../../src/diamond/shared/RouterTypes.sol";
import {MockERC20} from "../mocks/MockTokens.sol";
import {RouterFixture} from "./Fixture.sol";
import {MockStaticsDiamond} from "./mocks/MockStaticsSystem.sol";

contract RegistrationTest is RouterFixture {
    MockERC20 internal token;

    function setUp() public override {
        super.setUp();
        token = _newToken();
    }

    function test_RegistersOwnerNonceAndWeight() public {
        _give(1, alice);
        registry.activate(1, 2);
        _mature();
        vm.expectEmit(address(router));
        emit IRouterEvents.OperatorRegistered(1, alice, 1, 11_000, 11_000);
        _register(1, alice);
        (address owner, uint64 nonce, uint16 weight) = router.registrationOf(1);
        assertEq(owner, alice);
        assertEq(nonce, 1);
        assertEq(weight, 11_000);
        assertEq(router.effectiveWeight(1), 11_000);
        assertEq(router.totalEffectiveWeight(), 11_000);
        assertEq(uint8(router.registrationStatus(1)), uint8(RegistrationStatus.Valid));
    }

    function test_OnlyCurrentOwnerCanRegister() public {
        _give(1, alice);
        _mature();
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.NotOperatorOwner.selector, 1, outsider, alice));
        vm.prank(outsider);
        router.registerOperator(1);
    }

    function test_VaultInventoryCannotRegister() public {
        _mature();
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.VaultCannotRegister.selector, 5));
        vm.prank(address(vault));
        router.registerOperator(5);
    }

    function test_MaturityBoundaryAfterTransfer() public {
        _give(1, alice);
        uint64 expected = uint64(block.timestamp) + MATURITY;
        assertEq(router.eligibleAt(1), expected);
        vm.warp(expected - 1);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.OperatorNotMature.selector, 1, expected));
        _register(1, alice);
        vm.warp(expected);
        _register(1, alice);
    }

    function test_MaturityRunsFromTrackingStartForTokensMovedBeforeIt() public {
        statics = new MockStaticsDiamond(address(collection), address(vault));
        registry.setActiveConsumer(address(0));
        _give(3, alice); // moved while untracked
        registry.setActiveConsumer(address(statics));
        router = _deployRouter(address(authority));

        vm.expectRevert(IRouterErrors.TransferTrackingUnavailable.selector);
        _register(3, alice);
        assertEq(router.eligibleAt(3), 0);

        vm.warp(block.timestamp + 1 days);
        statics.startTracking();
        uint64 expected = uint64(block.timestamp) + MATURITY;
        assertEq(router.eligibleAt(3), expected);
        vm.warp(expected - 1);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.OperatorNotMature.selector, 3, expected));
        _register(3, alice);
        vm.warp(expected);
        _register(3, alice);
        (, uint64 nonce,) = router.registrationOf(3);
        assertEq(nonce, 0);
    }

    function test_MaturityDelayChangeAppliesToFutureRegistrationsOnly() public {
        _giveAndRegister(1, alice);
        vm.prank(address(authority));
        router.setMaturityDelay(14 days);
        assertEq(uint8(router.registrationStatus(1)), uint8(RegistrationStatus.Valid));
        _deposit(token, 10 ether);
        assertEq(router.pendingOperatorRewards(1, address(token)), 10 ether);

        _give(2, bob);
        vm.warp(block.timestamp + 14 days - 1);
        vm.expectRevert();
        _register(2, bob);
        vm.warp(block.timestamp + 1);
        _register(2, bob);
    }

    function test_CannotRegisterTwice() public {
        _giveAndRegister(1, alice);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.AlreadyRegistered.selector, 1));
        _register(1, alice);
    }

    function test_NewOwnerReplacesStaleRegistration() public {
        _giveAndRegister(1, alice);
        _giveAndRegister(2, carol);
        _deposit(token, 100 ether);

        collection.transfer(1, bob);
        _mature();
        vm.expectEmit(address(router));
        emit IRouterEvents.OperatorRegistrationForfeited(1, alice, 1, 10_000, 10_000);
        _register(1, bob);

        (address owner, uint64 nonce,) = router.registrationOf(1);
        assertEq(owner, bob);
        assertEq(nonce, 2);
        assertEq(router.pendingOperatorRewards(1, address(token)), 0, "new owner gets nothing retroactive");
        assertEq(router.pendingOperatorRewards(2, address(token)), 100 ether, "forfeiture went to carol");
        assertEq(router.totalEffectiveWeight(), 20_000);
    }

    function test_RegistrationStartsAtCurrentIndex() public {
        _giveAndRegister(1, alice);
        _deposit(token, 100 ether);
        _giveAndRegister(2, bob);
        assertEq(router.pendingOperatorRewards(2, address(token)), 0);
        _deposit(token, 100 ether);
        assertEq(router.pendingOperatorRewards(1, address(token)), 150 ether);
        assertEq(router.pendingOperatorRewards(2, address(token)), 50 ether);
    }

    function test_BatchRegistration() public {
        _give(1, alice);
        _give(2, alice);
        _mature();
        vm.prank(alice);
        router.registerOperators(_ids(1, 2));
        assertEq(router.totalEffectiveWeight(), 20_000);

        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidBatchSize.selector, 0));
        router.registerOperators(new uint256[](0));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidBatchSize.selector, 33));
        router.registerOperators(new uint256[](33));
        vm.stopPrank();
    }

    function test_RejectsOutOfRangeMultiplier() public {
        _give(1, alice);
        _mature();
        registry.setMultiplierOverride(1, 12_501);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidMultiplier.selector, 1, 12_501));
        _register(1, alice);
    }

    function test_RequiresTrackingConsumer() public {
        _give(1, alice);
        _mature();
        registry.setActiveConsumer(address(0));
        assertFalse(router.transferTrackingAvailable());
        vm.expectRevert(IRouterErrors.TransferTrackingUnavailable.selector);
        _register(1, alice);
        registry.setActiveConsumer(address(statics));
        assertTrue(router.transferTrackingAvailable());
        _register(1, alice);
    }
}
