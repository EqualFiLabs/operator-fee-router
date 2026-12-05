// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRouterErrors} from "../../src/diamond/interfaces/IRouterErrors.sol";
import {LibRouterStorage} from "../../src/diamond/libraries/LibRouterStorage.sol";
import {RegistrationStatus} from "../../src/diamond/shared/RouterTypes.sol";
import {MockERC20} from "../mocks/MockTokens.sol";
import {RouterFixture} from "./Fixture.sol";
import {MockFeeReceiver} from "./mocks/MockStaticsSystem.sol";

interface IPendingRecoveryReceiver {
    function acceptPendingGenesisRecovery(uint256 amount) external;
}

/// @dev A distributor before or after the router in the fee receiver's handoff.
contract MockDistributor {
    MockFeeReceiver internal immutable receiver;
    MockERC20 internal immutable statics;
    uint256 public pending;
    uint256 public received;

    constructor(MockFeeReceiver receiver_, MockERC20 statics_) {
        receiver = receiver_;
        statics = statics_;
    }

    function accept() external {
        receiver.acceptDistributor();
    }

    function holdPending(uint256 amount) external {
        statics.mint(address(this), amount);
        pending += amount;
    }

    function migratePendingGenesisRecovery(address successor) external returns (uint256 amount) {
        amount = pending;
        if (amount == 0) return 0;
        pending = 0;
        statics.transfer(successor, amount);
        IPendingRecoveryReceiver(successor).acceptPendingGenesisRecovery(amount);
    }

    function acceptPendingGenesisRecovery(uint256 amount) external {
        received += amount;
    }
}

contract GenesisRolesTest is RouterFixture {
    // ---------------------------------------------------------------------
    // Consumer
    // ---------------------------------------------------------------------

    function test_ConsumerHandoffStartsTracking() public view {
        assertEq(registry.activeConsumer(), address(router));
        assertEq(router.genesisTransferTrackingStartedAt(), block.timestamp);
        assertTrue(router.transferTrackingAvailable());
    }

    function test_ConsumerRoleNeedsTheRegistryOwnersProposal() public {
        router = _deployRouter(address(authority));
        vm.expectRevert("pending");
        router.acceptGenesisConsumerRole();
    }

    function test_TransitionRecordsOwnerChangesOnly() public {
        _give(1, alice);
        (uint64 nonce, uint64 at) = router.genesisTransferState(1);
        assertEq(nonce, 1);
        assertEq(at, block.timestamp);

        vm.warp(block.timestamp + 1 hours);
        registry.activate(1, 2);
        (nonce, at) = router.genesisTransferState(1);
        assertEq(nonce, 1, "activation is not a transfer");
        assertEq(at, block.timestamp - 1 hours);

        _give(1, bob);
        _give(1, alice);
        (nonce,) = router.genesisTransferState(1);
        assertEq(nonce, 3);
    }

    function test_TransitionOnlyFromTheRegistry() public {
        vm.prank(outsider);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, outsider));
        router.onGenesisTransition(1, alice, bob, 10_000, 10_000);
    }

    /// @dev The callback takes no lock, so an Operator transfer never fails because a router call is open.
    function test_TransitionSucceedsWhileTheRouterIsEntered() public {
        bytes32 statusSlot = bytes32(uint256(LibRouterStorage.ROUTER_STORAGE_SLOT) + 4);
        vm.store(address(router), statusSlot, bytes32(uint256(2)));
        _give(1, alice);
        (uint64 nonce,) = router.genesisTransferState(1);
        assertEq(nonce, 1);
    }

    // ---------------------------------------------------------------------
    // Fee distributor
    // ---------------------------------------------------------------------

    function test_DistributorRoleNeedsTheFeeReceiverOwnersProposal() public {
        vm.expectRevert("pending");
        router.acceptGenesisDistributorRole();
        _acceptDistributor();
        assertEq(feeReceiver.activeDistributor(), address(router));
        assertTrue(router.genesisRecoveryReady());
    }

    function test_HarvestSplitsFeesBetweenOperatorsAndTreasury() public {
        _acceptDistributor();
        _registerFeeAssets();
        _giveAndRegister(1, alice);
        registry.activate(2, 2); // 11,000 before the transfer resets it
        _giveAndRegister(2, bob);
        _accrueFees(1_000 ether, 500 ether);

        (uint256 staticsAmount, uint256 numeraireAmount) = router.harvestGenesisFees();
        assertEq(staticsAmount, 1_000 ether);
        assertEq(numeraireAmount, 500 ether);
        assertEq(router.rewardBook(address(staticsToken)).liability, 400 ether);
        assertEq(router.rewardBook(address(numeraireToken)).liability, 200 ether);
        assertEq(staticsToken.balanceOf(treasury), 600 ether);
        assertEq(numeraireToken.balanceOf(treasury), 300 ether);
        assertEq(router.pendingOperatorRewards(1, address(staticsToken)), 200 ether);
        assertEq(router.pendingOperatorRewards(2, address(numeraireToken)), 100 ether);
    }

    function test_HarvestPaysTheTreasuryWhileNobodyIsRegistered() public {
        _acceptDistributor();
        _registerFeeAssets();
        _accrueFees(1_000 ether, 500 ether);
        router.harvestGenesisFees();
        assertEq(staticsToken.balanceOf(treasury), 1_000 ether);
        assertEq(numeraireToken.balanceOf(treasury), 500 ether);
        assertEq(router.rewardBook(address(staticsToken)).liability, 0);
    }

    function test_HarvestPaysTheTreasuryForAnUnregisteredAsset() public {
        _acceptDistributor();
        _giveAndRegister(1, alice);
        _accrueFees(1_000 ether, 0);
        router.harvestGenesisFees();
        assertEq(staticsToken.balanceOf(treasury), 1_000 ether);
    }

    /// @dev Registration harvests first, so a newcomer never shares in fees that accrued before it.
    function test_NewRegistrantDoesNotShareEarlierFees() public {
        _acceptDistributor();
        _registerFeeAssets();
        _giveAndRegister(1, alice);
        _give(2, bob);
        _mature();
        _accrueFees(1_000 ether, 0);
        _register(2, bob);
        assertEq(router.pendingOperatorRewards(1, address(staticsToken)), 400 ether);
        assertEq(router.pendingOperatorRewards(2, address(staticsToken)), 0);
    }

    /// @dev A weight upgrade also harvests first, at the old weight.
    function test_UpgradeDoesNotShareEarlierFeesAtTheNewWeight() public {
        _acceptDistributor();
        _registerFeeAssets();
        _giveAndRegister(1, alice);
        _giveAndRegister(2, bob);
        _accrueFees(1_000 ether, 0);
        registry.activate(1, 5);
        router.syncOperator(1);
        assertEq(router.pendingOperatorRewards(1, address(staticsToken)), 200 ether);
        assertEq(router.pendingOperatorRewards(2, address(staticsToken)), 200 ether);
    }

    /// @dev Each harvest costs about 1.7M gas on the live pool, so a batch must not harvest once per upgrade.
    function test_BatchUpgradesHarvestOnce() public {
        _acceptDistributor();
        _registerFeeAssets();
        _giveAndRegister(1, alice);
        _giveAndRegister(2, bob);
        _giveAndRegister(3, carol);
        _accrueFees(1_000 ether, 0);
        registry.activate(1, 5);
        registry.activate(2, 5);
        uint256[] memory ids = new uint256[](3);
        (ids[0], ids[1], ids[2]) = (1, 2, 3);
        uint256 before = feeReceiver.harvestCount();
        router.syncOperators(ids);
        assertEq(feeReceiver.harvestCount() - before, 1);
        // Collected once, before either upgrade: every Operator shared the fees at its old Weight.
        assertEq(router.pendingOperatorRewards(1, address(staticsToken)), 133_333_333_333_333_333_333);
        assertEq(router.pendingOperatorRewards(3, address(staticsToken)), 133_333_333_333_333_333_333);

        _accrueFees(1_000 ether, 0);
        registry.activate(3, 5);
        address[] memory assets = new address[](1);
        assets[0] = address(staticsToken);
        uint256[] memory carols = new uint256[](1);
        carols[0] = 3;
        before = feeReceiver.harvestCount();
        vm.prank(carol);
        router.claimOperatorRewardsBatch(carols, assets, carol);
        assertEq(feeReceiver.harvestCount() - before, 1);
    }

    function test_SyncWithoutUpgradeDoesNotHarvest() public {
        _acceptDistributor();
        _registerFeeAssets();
        _giveAndRegister(1, alice);
        uint256 before = feeReceiver.harvestCount();
        router.syncOperator(1);
        assertEq(feeReceiver.harvestCount(), before);
    }

    function test_FailingFeeSourceDoesNotBlockRegistration() public {
        _acceptDistributor();
        _registerFeeAssets();
        _give(1, alice);
        _mature();
        vm.mockCallRevert(address(feeReceiver), abi.encodeWithSignature("harvest()"), "fee source down");
        _register(1, alice);
        assertEq(router.effectiveWeight(1), 10_000);
    }

    /// @dev A share change collects first, so fees attributed under the old share keep the old split.
    function test_ShareChangeSplitsEarlierFeesAtTheOldShare() public {
        _acceptDistributor();
        _registerFeeAssets();
        _giveAndRegister(1, alice);
        _accrueFees(1_000 ether, 0);
        vm.prank(address(authority));
        router.setGenesisRewardShareBps(0);
        assertEq(router.pendingOperatorRewards(1, address(staticsToken)), 400 ether);
        assertEq(staticsToken.balanceOf(treasury), 600 ether);

        _accrueFees(1_000 ether, 0);
        router.harvestGenesisFees();
        assertEq(router.pendingOperatorRewards(1, address(staticsToken)), 400 ether);
        assertEq(staticsToken.balanceOf(treasury), 1_600 ether);
    }

    function test_ClaimOnlyStaticsTakesNoGenesisValue() public {
        _acceptDistributor();
        _registerFeeAssets();
        _giveAndRegister(1, alice);
        vm.prank(address(authority));
        router.setRewardAssetEnabled(address(staticsToken), false);
        _accrueFees(1_000 ether, 0);
        router.harvestGenesisFees();
        _recover(500 ether);
        assertEq(router.pendingOperatorRewards(1, address(staticsToken)), 0);
        assertEq(router.rewardBook(address(staticsToken)).liability, 0);
        assertEq(staticsToken.balanceOf(treasury), 1_500 ether);
    }

    function test_FeeClaimMustDeliverExactlyWhatIsAttributed() public {
        _acceptDistributor();
        _registerFeeAssets();
        _accrueFees(1_000 ether, 0);
        feeReceiver.harvest();
        // The fee receiver reports the claim but sends nothing.
        vm.mockCall(
            address(feeReceiver),
            abi.encodeCall(MockFeeReceiver.claimDistributorFees, (address(staticsToken), address(router))),
            abi.encode(1_000 ether)
        );
        vm.expectRevert(
            abi.encodeWithSelector(
                IRouterErrors.InexactTokenTransfer.selector, address(staticsToken), 1_000 ether, 1_000 ether, 0
            )
        );
        router.harvestGenesisFees();
    }

    function test_ShareAndTreasuryAreAuthorityConfiguration() public {
        vm.prank(outsider);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, outsider));
        router.setGenesisRewardShareBps(10_000);
        vm.startPrank(address(authority));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidRewardShare.selector, 10_001));
        router.setGenesisRewardShareBps(10_001);
        router.setGenesisRewardShareBps(10_000);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidReceiver.selector, address(0)));
        router.setGenesisTreasury(address(0));
        router.setGenesisTreasury(carol);
        // Both survive finalization, like the other configuration powers.
        router.finalize();
        router.setGenesisRewardShareBps(5_000);
        vm.stopPrank();
        assertEq(router.genesisRewardShareBps(), 5_000);
        assertEq(router.genesisTreasury(), carol);
    }

    // ---------------------------------------------------------------------
    // Recovery distributor
    // ---------------------------------------------------------------------

    function test_RecoveryIsIndexedForRegisteredOperators() public {
        _registerFeeAssets();
        _giveAndRegister(1, alice);
        _giveAndRegister(2, bob);
        _recover(900 ether);
        assertEq(router.rewardBook(address(staticsToken)).liability, 900 ether);
        assertEq(router.pendingOperatorRewards(1, address(staticsToken)), 450 ether);
    }

    function test_RecoveryAtZeroWeightIsHeldUntilAnOperatorRegisters() public {
        _registerFeeAssets();
        _recover(900 ether);
        assertEq(router.pendingGenesisRecovery(), 900 ether);
        _giveAndRegister(1, alice);
        router.redistributeHeldForfeiture(address(staticsToken));
        assertEq(router.pendingOperatorRewards(1, address(staticsToken)), 900 ether);
    }

    function test_RecoveryNeedsTheTokensFirst() public {
        _registerFeeAssets();
        vm.prank(address(vault));
        vm.expectRevert(
            abi.encodeWithSelector(IRouterErrors.UnexpectedRecoveryFunds.selector, address(staticsToken), 1 ether, 0)
        );
        router.accrueGenesisRecovery(1 ether);
    }

    function test_RecoveryCallsOnlyFromTheVault() public {
        vm.startPrank(outsider);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, outsider));
        router.accrueGenesisRecovery(1 ether);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, outsider));
        router.checkpointGenesisRecovery(1, alice);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, outsider));
        router.migratePendingGenesisRecovery(outsider);
        vm.stopPrank();
        vm.prank(address(vault));
        router.checkpointGenesisRecovery(1, alice);
    }

    function test_PredecessorPendingRecoveryMovesInDuringTheHandoff() public {
        _registerFeeAssets();
        MockDistributor predecessor = new MockDistributor(feeReceiver, staticsToken);
        feeReceiver.proposeDistributor(address(predecessor));
        predecessor.accept();
        predecessor.holdPending(300 ether);

        _acceptDistributor();
        assertEq(predecessor.pending(), 0);
        assertEq(router.pendingGenesisRecovery(), 300 ether);
        assertEq(router.rewardBook(address(staticsToken)).liability, 300 ether);

        // Only the active distributor may push pending recovery in.
        vm.prank(address(predecessor));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, address(predecessor)));
        router.acceptPendingGenesisRecovery(1 ether);
    }

    function test_HeldRecoveryMovesOutToASuccessor() public {
        _registerFeeAssets();
        _acceptDistributor();
        _recover(300 ether);

        MockDistributor successor = new MockDistributor(feeReceiver, staticsToken);
        feeReceiver.proposeDistributor(address(successor));
        successor.accept();
        assertEq(successor.received(), 300 ether);
        assertEq(staticsToken.balanceOf(address(successor)), 300 ether);
        assertEq(router.pendingGenesisRecovery(), 0);
        assertEq(router.rewardBook(address(staticsToken)).liability, 0);
        assertEq(
            router.rewardBook(address(staticsToken)).totalAdded, router.rewardBook(address(staticsToken)).totalClaimed
        );
    }

    /// @dev Registration does not release held STATICS; a later handoff must not take it from registered Operators.
    function test_MigrationWhileOperatorsAreRegisteredReleasesHeldStatics() public {
        _registerFeeAssets();
        _acceptDistributor();
        _recover(900 ether);
        assertEq(router.pendingGenesisRecovery(), 900 ether);
        _giveAndRegister(1, alice);
        assertEq(router.pendingGenesisRecovery(), 0);

        MockDistributor successor = new MockDistributor(feeReceiver, staticsToken);
        feeReceiver.proposeDistributor(address(successor));
        successor.accept();
        assertEq(successor.received(), 0);
        assertEq(staticsToken.balanceOf(address(successor)), 0);
        (uint256 held,) = router.heldForfeiture(address(staticsToken));
        assertEq(held, 0);
        assertEq(router.pendingOperatorRewards(1, address(staticsToken)), 900 ether);
    }

    /// @dev Once replaced, the router accepts no more pending recovery, so its stray STATICS stays surplus.
    function test_PendingRecoveryIsAcceptedOnlyDuringAHandoffIntoTheRouter() public {
        _registerFeeAssets();
        _acceptDistributor();
        MockDistributor successor = new MockDistributor(feeReceiver, staticsToken);
        feeReceiver.proposeDistributor(address(successor));
        successor.accept();

        staticsToken.mint(address(router), 77 ether);
        vm.prank(address(successor));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, address(successor)));
        router.acceptPendingGenesisRecovery(77 ether);
        assertEq(router.availableSurplus(address(staticsToken)), 77 ether);
        assertEq(staticsToken.balanceOf(treasury), 0);
    }

    function test_DefaultedBorrowersRegistrationIsForfeited() public {
        _registerFeeAssets();
        _giveAndRegister(1, alice);
        _giveAndRegister(2, bob);
        vm.prank(address(vault));
        router.checkpointGenesisRecovery(1, alice);
        collection.transfer(1, address(vault));
        _recover(900 ether);
        assertEq(uint8(router.registrationStatus(1)), uint8(RegistrationStatus.Stale));
        router.syncOperator(1);
        assertEq(router.pendingOperatorRewards(2, address(staticsToken)), 900 ether);
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    function _acceptDistributor() internal {
        feeReceiver.proposeDistributor(address(router));
        router.acceptGenesisDistributorRole();
    }

    function _registerFeeAssets() internal {
        vm.startPrank(address(authority));
        router.registerRewardAsset(address(staticsToken));
        router.registerRewardAsset(address(numeraireToken));
        vm.stopPrank();
    }

    function _accrueFees(uint256 staticsAmount, uint256 numeraireAmount) internal {
        staticsToken.mint(address(feeReceiver), staticsAmount);
        numeraireToken.mint(address(feeReceiver), numeraireAmount);
        feeReceiver.accrueFees(address(staticsToken), staticsAmount);
        feeReceiver.accrueFees(address(numeraireToken), numeraireAmount);
    }

    /// @dev The vault's sequence: transfer the STATICS, then report it.
    function _recover(uint256 amount) internal {
        staticsToken.mint(address(router), amount);
        vm.prank(address(vault));
        router.accrueGenesisRecovery(amount);
    }
}
