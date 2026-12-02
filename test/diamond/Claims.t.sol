// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRouterErrors} from "../../src/diamond/interfaces/IRouterErrors.sol";
import {IRouterEvents} from "../../src/diamond/interfaces/IRouterEvents.sol";
import {RegistrationStatus} from "../../src/diamond/shared/RouterTypes.sol";
import {MockERC20} from "../mocks/MockTokens.sol";
import {RouterFixture} from "./Fixture.sol";

contract ClaimsTest is RouterFixture {
    MockERC20 internal usd;
    MockERC20 internal eth;

    function setUp() public override {
        super.setUp();
        usd = _newToken();
        eth = _newToken();
        _giveAndRegister(1, alice);
        _giveAndRegister(2, alice);
        _giveAndRegister(3, bob);
        _deposit(usd, 300 ether);
        _deposit(eth, 30 ether);
    }

    function test_ClaimPaysExactly() public {
        vm.expectEmit(address(router));
        emit IRouterEvents.OperatorRewardsClaimed(1, alice, address(usd), receiver, 100 ether);
        vm.prank(alice);
        uint256 amount = router.claimOperatorRewards(1, address(usd), receiver);
        assertEq(amount, 100 ether);
        assertEq(usd.balanceOf(receiver), 100 ether);
        assertEq(router.rewardBook(address(usd)).liability, 200 ether);
        assertEq(router.rewardBook(address(usd)).totalClaimed, 100 ether);
        assertEq(router.pendingOperatorRewards(1, address(usd)), 0);

        vm.expectRevert(IRouterErrors.NoRewards.selector);
        vm.prank(alice);
        router.claimOperatorRewards(1, address(usd), receiver);
    }

    function test_ClaimRequiresOwnerRegistrationAndReceiver() public {
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.NotOperatorOwner.selector, 3, alice, bob));
        vm.prank(alice);
        router.claimOperatorRewards(3, address(usd), alice);

        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.NotRegistered.selector, 9));
        vm.prank(alice);
        router.claimOperatorRewards(9, address(usd), alice);

        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidReceiver.selector, address(0)));
        router.claimOperatorRewards(1, address(usd), address(0));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidReceiver.selector, address(router)));
        router.claimOperatorRewards(1, address(usd), address(router));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.RewardAssetNotRegistered.selector, outsider));
        router.claimOperatorRewards(1, outsider, alice);
        vm.stopPrank();
    }

    function test_StaleClaimReturnsZeroAndForfeits() public {
        collection.transfer(3, carol);
        vm.prank(bob);
        assertEq(router.claimOperatorRewards(3, address(usd), bob), 0);
        assertEq(usd.balanceOf(bob), 0);
        assertEq(uint8(router.registrationStatus(3)), uint8(RegistrationStatus.None));
        assertEq(router.pendingOperatorRewards(1, address(usd)), 150 ether);

        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.NotRegistered.selector, 3));
        vm.prank(carol);
        router.claimOperatorRewards(3, address(usd), carol);
    }

    function test_ClaimAppliesPendingUpgradeFirst() public {
        registry.activate(1, 1);
        vm.prank(alice);
        router.claimOperatorRewards(1, address(usd), alice);
        assertEq(router.effectiveWeight(1), 10_500);
        assertEq(router.totalEffectiveWeight(), 30_500);
    }

    function test_BatchClaimAggregatesOneTransferPerAsset() public {
        vm.prank(alice);
        uint256[] memory amounts =
            router.claimOperatorRewardsBatch(_ids(1, 2), _addresses(address(usd), address(eth)), receiver);
        assertEq(amounts[0], 200 ether);
        assertEq(amounts[1], 20 ether);
        assertEq(usd.balanceOf(receiver), 200 ether);
        assertEq(eth.balanceOf(receiver), 20 ether);
        assertEq(router.rewardBook(address(usd)).liability, 100 ether);
        assertEq(router.rewardBook(address(eth)).liability, 10 ether);

        vm.prank(alice);
        amounts = router.claimOperatorRewardsBatch(_ids(1, 2), _addresses(address(usd)), receiver);
        assertEq(amounts[0], 0, "batch does not revert on zero");
    }

    function test_BatchClaimSkipsStaleEntries() public {
        collection.transfer(2, carol);
        vm.prank(alice);
        uint256[] memory amounts = router.claimOperatorRewardsBatch(_ids(1, 2), _addresses(address(usd)), alice);
        // Operator 1 is settled before 2 is forfeited, so its half of the forfeiture stays pending.
        assertEq(amounts[0], 100 ether);
        assertEq(router.pendingOperatorRewards(1, address(usd)), 50 ether);
        assertEq(uint8(router.registrationStatus(2)), uint8(RegistrationStatus.None));
        assertEq(router.pendingOperatorRewards(3, address(usd)), 150 ether);
    }

    function test_BatchClaimProcessingStaleEntriesFirstCollectsRedistribution() public {
        collection.transfer(2, carol);
        vm.prank(alice);
        uint256[] memory amounts = router.claimOperatorRewardsBatch(_ids(2, 1), _addresses(address(usd)), alice);
        assertEq(amounts[0], 150 ether);
    }

    function test_BatchClaimRequiresOwnershipOfEveryValidEntry() public {
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.NotOperatorOwner.selector, 3, alice, bob));
        vm.prank(alice);
        router.claimOperatorRewardsBatch(_ids(1, 3), _addresses(address(usd)), alice);
    }

    function test_BatchClaimValidation() public {
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidBatchSize.selector, 0));
        router.claimOperatorRewardsBatch(_ids(1), new address[](0), alice);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidBatchSize.selector, 0));
        router.claimOperatorRewardsBatch(new uint256[](0), _addresses(address(usd)), alice);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.RewardAssetNotRegistered.selector, outsider));
        router.claimOperatorRewardsBatch(_ids(1), _addresses(address(usd), outsider), alice);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidReceiver.selector, address(0)));
        router.claimOperatorRewardsBatch(_ids(1), _addresses(address(usd)), address(0));
        vm.stopPrank();
    }

    function test_PendingAllViews() public view {
        (address[] memory assets, uint256[] memory amounts) = router.pendingOperatorRewardsAll(1);
        assertEq(assets.length, 2);
        assertEq(assets[0], address(usd));
        assertEq(amounts[0], 100 ether);
        assertEq(amounts[1], 10 ether);
    }
}
