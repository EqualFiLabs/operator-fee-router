// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {DeployOperatorFeeRouterDiamond} from "../../../script/DeployOperatorFeeRouterDiamond.s.sol";
import {IOperatorFeeRouterDiamond} from "../../../src/diamond/interfaces/IOperatorFeeRouterDiamond.sol";
import {IRouterErrors} from "../../../src/diamond/interfaces/IRouterErrors.sol";
import {RegistrationStatus, RewardBook, SyncResult} from "../../../src/diamond/shared/RouterTypes.sol";

interface IForkCollection {
    function ownerOf(uint256 id) external view returns (address);
    function transferFrom(address from, address to, uint256 id) external;
    function locked(uint256 id) external view returns (bool);
}

interface IForkRegistry {
    function activeConsumer() external view returns (address);
    function proposeConsumer(address consumer) external;
    function tierOf(uint256 id) external view returns (uint8);
    function multiplierBps(uint256 id) external view returns (uint16);
    function tierCost(uint8 tier) external view returns (uint256);
    function activate(uint256 id, uint8 targetTier) external returns (uint256 paid);
}

interface IForkFeeReceiver {
    function activeDistributor() external view returns (address);
    function proposeDistributor(address distributor) external;
    function distributorClaimable(address distributor, address asset) external view returns (uint256);
}

interface IForkLaunchDistributor {
    function finalized() external view returns (bool);
    function finalizeLaunchRewards() external;
    function registered(uint256 id) external view returns (bool);
    function pendingGenesisRecovery() external view returns (uint256);
    function accountedCustody(address asset) external view returns (uint256);
}

interface IForkVault {
    function creditOriginationFee() external view returns (uint256);
    function openGenesisCredit(uint256 id, uint256 principal) external payable;
    function recoverGenesisCredit(uint256 id) external;
    function RECOVERY_RESIDUAL() external view returns (uint256);
    function recoveryCallerShareBps() external view returns (uint16);
}

interface IForkWeth {
    function deposit() external payable;
    function approve(address spender, uint256 amount) external returns (bool);
}

interface IForkPermit2 {
    function approve(address token, address spender, uint160 amount, uint48 expiration) external;
}

interface IForkUniversalRouter {
    function execute(bytes calldata commands, bytes[] calldata inputs, uint256 deadline) external payable;
}

/// @dev A distributor that takes the role from the router and records the recovery handed to it.
contract ForkSuccessorDistributor {
    address public immutable genesisRecoveryVault;
    address public immutable genesisRecoveryAsset;
    uint256 public received;

    constructor(address vault, address statics) {
        genesisRecoveryVault = vault;
        genesisRecoveryAsset = statics;
    }

    function accept(address feeReceiver) external {
        IForkFeeReceiverAccept(feeReceiver).acceptDistributor();
    }

    function genesisRecoveryReady() external pure returns (bool) {
        return true;
    }

    function acceptPendingGenesisRecovery(uint256 amount) external {
        received += amount;
    }
}

interface IForkFeeReceiverAccept {
    function acceptDistributor() external;
}

/// @dev The real deployment script, without broadcasting or writing evidence.
contract ForkDeployHarness is DeployOperatorFeeRouterDiamond {
    address internal immutable deployer;

    constructor(address deployer_) {
        deployer = deployer_;
    }

    function _deployer() internal view override returns (address) {
        return deployer;
    }

    function _writeCandidate(Deployment memory, Dependencies memory) internal override {}
}

/// @dev The router as the registry's consumer and the fee receiver's distributor, against the deployed Genesis
/// system at a pinned Robinhood Chain block. Only the Safe's and the router timelock's authority are impersonated.
contract RouterGenesisHandoffForkTest is Test {
    uint256 internal constant FORK_BLOCK = 129_816_125;

    address internal constant COLLECTION = 0xad5E9F96A91D1A6F550580b157af2068A0e8F0BE;
    address internal constant REGISTRY = 0xfC62e99CaE93878f83801f3d6Bb4f1762E720B30;
    address internal constant VAULT = 0x8AAAF9a22f439589987B8f1e69d79ca4f648C297;
    address internal constant FEE_RECEIVER = 0x4aa7237527A120c5aFD8Eb89718b57DaB3EDb6cc;
    address internal constant LAUNCH_DISTRIBUTOR = 0xB6583f04e8C606e9F07E39e754Aba77B250Dc3FD;
    address internal constant STATICS = 0x2d8d6F4A93AcD7a916A5a654ec8b690bA3B3EAdd;
    address internal constant WETH = 0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73;
    address internal constant TREASURY = 0x0Ce4140f3Ab03024623a75F248D467912C7E1725;
    address internal constant GENESIS_SAFE = 0x603A8A2f22ac1d61E9c932A4F6Fa23170CEcb9Ff;
    address internal constant ROUTER_TIMELOCK = 0x94829084Fca41ECE4648D328caEfc813a4Bc8A5b;
    address internal constant UNIVERSAL_ROUTER = 0x8876789976dEcBfCbBbe364623C63652db8C0904;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address internal constant POOL_HOOKS = 0x4e3468951D49f2EEa976eD0D6e75fFCb44a9a544;
    uint24 internal constant POOL_FEE = 15_000;
    int24 internal constant POOL_TICK_SPACING = 100;

    struct PoolKey {
        address currency0;
        address currency1;
        uint24 fee;
        int24 tickSpacing;
        address hooks;
    }

    struct ExactInputSingle {
        PoolKey key;
        bool zeroForOne;
        uint128 amountIn;
        uint128 amountOutMinimum;
        uint256 maxHopSlippage;
        bytes hookData;
    }

    IForkCollection internal collection = IForkCollection(COLLECTION);
    IForkRegistry internal registry = IForkRegistry(REGISTRY);
    IForkFeeReceiver internal feeReceiver = IForkFeeReceiver(FEE_RECEIVER);
    IForkLaunchDistributor internal launch = IForkLaunchDistributor(LAUNCH_DISTRIBUTOR);
    IForkVault internal vault = IForkVault(VAULT);
    IOperatorFeeRouterDiamond internal router;
    address internal trader = makeAddr("trader");

    function setUp() public {
        if (!vm.envExists("ROBINHOOD_MAINNET")) {
            vm.skip(true, "ROBINHOOD_MAINNET is not configured");
            return;
        }
        vm.createSelectFork(vm.envString("ROBINHOOD_MAINNET"), FORK_BLOCK);
        assertEq(block.chainid, 4_663);
        router = new ForkDeployHarness(makeAddr("deployer")).run().diamond;
    }

    // ---------------------------------------------------------------------
    // Handoff
    // ---------------------------------------------------------------------

    function testFork_HandoffMovesBothRolesToTheRouter() public {
        assertEq(feeReceiver.activeDistributor(), LAUNCH_DISTRIBUTOR);
        assertEq(registry.activeConsumer(), LAUNCH_DISTRIBUTOR);
        assertFalse(router.transferTrackingAvailable());

        _handoff();

        assertEq(feeReceiver.activeDistributor(), address(router));
        assertEq(registry.activeConsumer(), address(router));
        assertTrue(launch.finalized());
        assertEq(router.genesisTransferTrackingStartedAt(), block.timestamp);
        assertTrue(router.transferTrackingAvailable());
        assertTrue(router.genesisRecoveryReady());
        assertEq(router.genesisRecoveryVault(), VAULT);
        assertEq(router.genesisRecoveryAsset(), STATICS);
        assertEq(router.pendingGenesisRecovery(), 0);
    }

    function testFork_HandoffStepsOnlyCompleteWhatTheSafeProposed() public {
        vm.expectRevert();
        router.acceptGenesisDistributorRole();
        vm.expectRevert();
        router.acceptGenesisConsumerRole();

        // The launch distributor cannot finalize while it is still the fee distributor.
        vm.prank(GENESIS_SAFE);
        vm.expectRevert();
        launch.finalizeLaunchRewards();
    }

    // ---------------------------------------------------------------------
    // Transfers and registration
    // ---------------------------------------------------------------------

    function testFork_TransfersRecordNoncesAndForfeitLazily() public {
        _handoff();
        _registerRewardAssets();
        uint256[] memory ids = _freeOperators(2, false);
        (uint256 one, uint256 two) = (ids[0], ids[1]);
        address ownerOne = collection.ownerOf(one);
        address ownerTwo = collection.ownerOf(two);

        // Nobody can register before maturity from the handoff.
        vm.prank(ownerOne);
        vm.expectRevert(
            abi.encodeWithSelector(IRouterErrors.OperatorNotMature.selector, one, block.timestamp + 6 hours)
        );
        router.registerOperator(one);
        vm.warp(block.timestamp + 6 hours);
        vm.prank(ownerOne);
        router.registerOperator(one);
        vm.prank(ownerTwo);
        router.registerOperator(two);
        uint256 weightOne = registry.multiplierBps(one);
        uint256 weightTwo = registry.multiplierBps(two);
        assertEq(router.totalEffectiveWeight(), weightOne + weightTwo);

        // A contributor's WETH deposit, as a game would make.
        uint256 deposit = (weightOne + weightTwo) * 1e14;
        _depositWeth(deposit);
        assertEq(router.pendingOperatorRewards(one, WETH), weightOne * 1e14);

        // A sale bumps the nonce and resets the tier; the seller's accrual goes to the other registrant.
        address buyer = makeAddr("buyer");
        vm.prank(ownerOne);
        collection.transferFrom(ownerOne, buyer, one);
        (uint64 nonce, uint64 transferredAt) = router.genesisTransferState(one);
        assertEq(nonce, 1);
        assertEq(transferredAt, block.timestamp);
        assertEq(uint8(router.registrationStatus(one)), uint8(RegistrationStatus.Stale));
        vm.prank(ownerOne);
        assertEq(router.claimOperatorRewards(one, WETH, ownerOne), 0);
        assertApproxEqAbs(router.pendingOperatorRewards(two, WETH), deposit, 1);

        // The buyer waits out maturity from the transfer.
        vm.prank(buyer);
        vm.expectRevert(
            abi.encodeWithSelector(IRouterErrors.OperatorNotMature.selector, one, block.timestamp + 6 hours)
        );
        router.registerOperator(one);
        vm.warp(block.timestamp + 6 hours);
        vm.prank(buyer);
        router.registerOperator(one);

        // A round trip is caught by the nonce alone.
        address friend = makeAddr("friend");
        vm.prank(ownerTwo);
        collection.transferFrom(ownerTwo, friend, two);
        vm.prank(friend);
        collection.transferFrom(friend, ownerTwo, two);
        assertEq(collection.ownerOf(two), ownerTwo);
        assertEq(uint8(router.syncOperator(two)), uint8(SyncResult.Forfeited));
        assertApproxEqAbs(router.pendingOperatorRewards(one, WETH), deposit, 2);

        // Returning an Operator to the vault invalidates it, and vault inventory never registers.
        vm.prank(buyer);
        collection.transferFrom(buyer, VAULT, one);
        router.syncOperator(one);
        assertEq(router.totalEffectiveWeight(), 0);
        (uint256 held,) = router.heldForfeiture(WETH);
        assertApproxEqAbs(held, deposit, 2);
        vm.warp(block.timestamp + 6 hours);
        vm.prank(VAULT);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.VaultCannotRegister.selector, one));
        router.registerOperator(one);
        _assertBacked(WETH);
    }

    function testFork_ActivationKeepsTheNonceAndUpgradesOnSync() public {
        _handoff();
        _registerRewardAssets();
        uint256 id = _tierZeroOperator();
        address owner = collection.ownerOf(id);
        vm.warp(block.timestamp + 6 hours);
        vm.prank(owner);
        router.registerOperator(id);
        assertEq(router.effectiveWeight(id), 10_000);

        uint256 cost = registry.tierCost(1);
        _buyStatics(owner, cost);
        vm.startPrank(owner);
        IERC20(STATICS).approve(REGISTRY, cost);
        registry.activate(id, 1);
        vm.stopPrank();

        (uint64 nonce,) = router.genesisTransferState(id);
        assertEq(nonce, 0);
        assertEq(uint8(router.syncOperator(id)), uint8(SyncResult.Upgraded));
        assertEq(router.effectiveWeight(id), registry.multiplierBps(id));
    }

    /// @dev Logs what an Operator transfer costs with each consumer. The launch distributor settles two assets in its
    /// callback; the router only writes the transfer record.
    function testFork_TransferGasByConsumer() public {
        uint256[] memory registeredWithLaunch = _freeOperators(2, true);
        uint256 launchGas = _transferGas(registeredWithLaunch[0]);
        emit log_named_uint("transfer gas, launch distributor consumer", launchGas);

        _handoff();
        _registerRewardAssets();
        uint256 id = registeredWithLaunch[1];
        vm.warp(block.timestamp + 6 hours);
        address owner = collection.ownerOf(id);
        vm.prank(owner);
        router.registerOperator(id);
        uint256 routerGas = _transferGas(id);
        emit log_named_uint("transfer gas, router consumer", routerGas);
        assertLt(routerGas, launchGas);
    }

    // ---------------------------------------------------------------------
    // Fee revenue
    // ---------------------------------------------------------------------

    function testFork_FeeRevenueGoesToTheTreasuryWhileNobodyIsRegistered() public {
        _handoff();
        _registerRewardAssets();
        _swapBothWays(20 ether);

        uint256 treasuryStatics = IERC20(STATICS).balanceOf(TREASURY);
        uint256 treasuryWeth = IERC20(WETH).balanceOf(TREASURY);
        (uint256 staticsAmount, uint256 wethAmount) = router.harvestGenesisFees();
        emit log_named_decimal_uint("STATICS fees from 20 WETH round trip", staticsAmount, 18);
        emit log_named_decimal_uint("WETH fees from 20 WETH round trip", wethAmount, 18);
        assertGt(staticsAmount, 0, "no STATICS fees");
        assertGt(wethAmount, 0, "no WETH fees");
        assertEq(IERC20(STATICS).balanceOf(TREASURY) - treasuryStatics, staticsAmount);
        assertEq(IERC20(WETH).balanceOf(TREASURY) - treasuryWeth, wethAmount);
        assertEq(router.rewardBook(STATICS).liability, 0);
        assertEq(router.rewardBook(WETH).liability, 0);
    }

    function testFork_FeeRevenueSplitsBetweenOperatorsAndTreasury() public {
        _handoff();
        _registerRewardAssets();
        uint256[] memory ids = _freeOperators(3, false);
        vm.warp(block.timestamp + 6 hours);
        uint256 totalWeight;
        for (uint256 i; i < ids.length; ++i) {
            vm.prank(collection.ownerOf(ids[i]));
            router.registerOperator(ids[i]);
            totalWeight += registry.multiplierBps(ids[i]);
        }

        _swapBothWays(20 ether);
        uint256 claimableStatics = feeReceiver.distributorClaimable(address(router), STATICS);
        uint256 treasuryStatics = IERC20(STATICS).balanceOf(TREASURY);
        uint256 treasuryWeth = IERC20(WETH).balanceOf(TREASURY);
        (uint256 staticsAmount, uint256 wethAmount) = router.harvestGenesisFees();
        assertGe(staticsAmount, claimableStatics);
        assertGt(wethAmount, 0);

        uint256 operatorStatics = staticsAmount * 4_000 / 10_000;
        uint256 operatorWeth = wethAmount * 4_000 / 10_000;
        assertEq(router.rewardBook(STATICS).liability, operatorStatics);
        assertEq(router.rewardBook(WETH).liability, operatorWeth);
        assertEq(IERC20(STATICS).balanceOf(TREASURY) - treasuryStatics, staticsAmount - operatorStatics);
        assertEq(IERC20(WETH).balanceOf(TREASURY) - treasuryWeth, wethAmount - operatorWeth);

        // Each registrant earns its weight's share and claims it.
        uint256 id = ids[0];
        address owner = collection.ownerOf(id);
        uint256 expected = operatorWeth * registry.multiplierBps(id) / totalWeight;
        uint256 pending = router.pendingOperatorRewards(id, WETH);
        assertApproxEqAbs(pending, expected, 1);
        uint256 before = IERC20(WETH).balanceOf(owner);
        vm.prank(owner);
        router.claimOperatorRewards(id, WETH, owner);
        assertEq(IERC20(WETH).balanceOf(owner) - before, pending);
        _assertBacked(STATICS);
        _assertBacked(WETH);
    }

    /// @dev Registration harvests first, so fees that built up in the pool go to those already registered.
    function testFork_NewRegistrantDoesNotShareEarlierFees() public {
        _handoff();
        _registerRewardAssets();
        uint256[] memory ids = _freeOperators(2, false);
        vm.warp(block.timestamp + 6 hours);
        address early = collection.ownerOf(ids[0]);
        address late = collection.ownerOf(ids[1]);
        vm.prank(early);
        uint256 gasBefore = gasleft();
        router.registerOperator(ids[0]);
        emit log_named_uint("registration gas, nothing to harvest", gasBefore - gasleft());

        _swapBothWays(20 ether);
        uint256 lateBefore = router.rewardBook(WETH).liability;
        vm.prank(late);
        gasBefore = gasleft();
        router.registerOperator(ids[1]);
        emit log_named_uint("registration gas, harvesting both assets", gasBefore - gasleft());
        uint256 harvested = router.rewardBook(WETH).liability - lateBefore;
        emit log_named_uint("WETH fees harvested by the late registration, Operator share", harvested);
        assertGt(harvested, 0);
        assertEq(router.pendingOperatorRewards(ids[1], WETH), 0);
        assertApproxEqAbs(router.pendingOperatorRewards(ids[0], WETH), harvested, 1);
    }

    // ---------------------------------------------------------------------
    // Credit recovery
    // ---------------------------------------------------------------------

    function testFork_CreditRecoveryPaysRegisteredOperators() public {
        _handoff();
        _registerRewardAssets();
        uint256[] memory ids = _freeOperators(2, false);
        (uint256 borrowerId, uint256 otherId) = (ids[0], ids[1]);
        address borrower = collection.ownerOf(borrowerId);
        address other = collection.ownerOf(otherId);
        vm.warp(block.timestamp + 6 hours);
        vm.prank(borrower);
        router.registerOperator(borrowerId);
        vm.prank(other);
        router.registerOperator(otherId);

        uint256 fee = vault.creditOriginationFee();
        vm.deal(borrower, fee);
        vm.prank(borrower);
        vault.openGenesisCredit{value: fee}(borrowerId, 1_000 ether);
        assertTrue(collection.locked(borrowerId));

        vm.warp(block.timestamp + 30 days + 1 hours + 1);
        address keeper = makeAddr("keeper");
        vm.prank(keeper);
        vault.recoverGenesisCredit(borrowerId);

        uint256 residual = vault.RECOVERY_RESIDUAL();
        uint256 distributed = residual - residual * vault.recoveryCallerShareBps() / 10_000;
        assertEq(collection.ownerOf(borrowerId), VAULT);
        (uint64 nonce,) = router.genesisTransferState(borrowerId);
        assertEq(nonce, 1);
        assertEq(router.rewardBook(STATICS).liability, distributed);

        // The defaulted borrower's share is forfeited to the remaining registrant.
        assertEq(uint8(router.syncOperator(borrowerId)), uint8(SyncResult.Forfeited));
        assertApproxEqAbs(router.pendingOperatorRewards(otherId, STATICS), distributed, 1);
        _assertBacked(STATICS);
    }

    /// @dev The launch distributor holds no pending recovery at the pinned block, so some is written into its
    /// storage first. The live fee receiver migrates it into the router under its own lock, and out again later.
    function testFork_PendingRecoveryMigratesInAndOutAtZeroWeight() public {
        _registerRewardAssets();
        uint256 amount = 1_234 ether;
        _seedLaunchPendingRecovery(amount);

        _handoff();
        assertEq(launch.pendingGenesisRecovery(), 0);
        assertEq(router.pendingGenesisRecovery(), amount);
        assertEq(router.rewardBook(STATICS).liability, amount);
        _assertBacked(STATICS);

        ForkSuccessorDistributor successor = _replaceRouterAsDistributor();
        assertEq(successor.received(), amount);
        assertEq(IERC20(STATICS).balanceOf(address(successor)), amount);
        assertEq(router.pendingGenesisRecovery(), 0);
        assertFalse(router.genesisRecoveryReady());
        _assertBacked(STATICS);
    }

    /// @dev Once an Operator is registered, a handoff away releases held STATICS to it instead of migrating it.
    function testFork_HandoffAwayReleasesHeldRecoveryToRegisteredOperators() public {
        _registerRewardAssets();
        uint256 amount = 1_234 ether;
        _seedLaunchPendingRecovery(amount);
        _handoff();

        uint256 id = _freeOperators(1, false)[0];
        vm.warp(block.timestamp + 6 hours);
        vm.prank(collection.ownerOf(id));
        router.registerOperator(id);
        uint256 earned = router.pendingOperatorRewards(id, STATICS);

        ForkSuccessorDistributor successor = _replaceRouterAsDistributor();
        assertEq(successor.received(), 0);
        assertEq(IERC20(STATICS).balanceOf(address(successor)), 0);
        assertEq(router.pendingOperatorRewards(id, STATICS), earned + amount);
        _assertBacked(STATICS);

        // The replaced router accepts no further pending recovery from its successor.
        vm.prank(address(successor));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, address(successor)));
        router.acceptPendingGenesisRecovery(1);
    }

    // ---------------------------------------------------------------------
    // Callers
    // ---------------------------------------------------------------------

    function testFork_RolesRejectStrangers() public {
        _handoff();
        address stranger = makeAddr("stranger");
        vm.startPrank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, stranger));
        router.onGenesisTransition(1, stranger, stranger, 10_000, 10_000);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, stranger));
        router.accrueGenesisRecovery(1 ether);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, stranger));
        router.checkpointGenesisRecovery(1, stranger);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, stranger));
        router.acceptPendingGenesisRecovery(1 ether);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, stranger));
        router.migratePendingGenesisRecovery(stranger);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, stranger));
        router.setGenesisRewardShareBps(10_000);
        vm.stopPrank();

        // The launch distributor, now finalized and no longer active, cannot push value in either.
        vm.prank(LAUNCH_DISTRIBUTOR);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, LAUNCH_DISTRIBUTOR));
        router.acceptPendingGenesisRecovery(1 ether);
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    /// @dev The Safe batch: distributor handoff, launch finalization, consumer handoff.
    function _handoff() internal {
        uint256 gasBefore = gasleft();
        _handoffCalls();
        emit log_named_uint("handoff gas, five calls", gasBefore - gasleft());
    }

    function _handoffCalls() internal {
        vm.prank(GENESIS_SAFE);
        feeReceiver.proposeDistributor(address(router));
        router.acceptGenesisDistributorRole();
        vm.prank(GENESIS_SAFE);
        launch.finalizeLaunchRewards();
        vm.prank(GENESIS_SAFE);
        registry.proposeConsumer(address(router));
        router.acceptGenesisConsumerRole();
    }

    /// @dev Writes pending recovery into the launch distributor, with matching custody and STATICS balance.
    function _seedLaunchPendingRecovery(uint256 amount) internal {
        bytes32 pendingSlot = _lastSlotRead(abi.encodeCall(IForkLaunchDistributor.pendingGenesisRecovery, ()));
        bytes32 custodySlot = _lastSlotRead(abi.encodeCall(IForkLaunchDistributor.accountedCustody, (STATICS)));
        vm.store(LAUNCH_DISTRIBUTOR, pendingSlot, bytes32(amount));
        vm.store(LAUNCH_DISTRIBUTOR, custodySlot, bytes32(uint256(vm.load(LAUNCH_DISTRIBUTOR, custodySlot)) + amount));
        deal(STATICS, LAUNCH_DISTRIBUTOR, IERC20(STATICS).balanceOf(LAUNCH_DISTRIBUTOR) + amount);
        assertEq(launch.pendingGenesisRecovery(), amount);
    }

    function _lastSlotRead(bytes memory call) internal returns (bytes32) {
        vm.record();
        (bool ok,) = LAUNCH_DISTRIBUTOR.staticcall(call);
        require(ok, "launch distributor view");
        (bytes32[] memory reads,) = vm.accesses(LAUNCH_DISTRIBUTOR);
        return reads[reads.length - 1];
    }

    function _replaceRouterAsDistributor() internal returns (ForkSuccessorDistributor successor) {
        successor = new ForkSuccessorDistributor(VAULT, STATICS);
        vm.prank(GENESIS_SAFE);
        feeReceiver.proposeDistributor(address(successor));
        successor.accept(FEE_RECEIVER);
        assertEq(feeReceiver.activeDistributor(), address(successor));
    }

    function _registerRewardAssets() internal {
        vm.startPrank(ROUTER_TIMELOCK);
        router.registerRewardAsset(STATICS);
        router.registerRewardAsset(WETH);
        vm.stopPrank();
    }

    /// @dev Unlocked Operators outside the vault, optionally only those registered with the launch distributor.
    function _freeOperators(uint256 count, bool launchRegistered) internal view returns (uint256[] memory ids) {
        ids = new uint256[](count);
        uint256 found;
        for (uint256 id = 1; id <= 5_555 && found < count; ++id) {
            address owner = collection.ownerOf(id);
            if (owner == VAULT || owner.code.length != 0 || collection.locked(id)) continue;
            if (launchRegistered && !launch.registered(id)) continue;
            ids[found++] = id;
        }
        require(found == count, "not enough free Operators");
    }

    function _tierZeroOperator() internal view returns (uint256) {
        for (uint256 id = 1; id <= 5_555; ++id) {
            address owner = collection.ownerOf(id);
            if (owner == VAULT || owner.code.length != 0 || collection.locked(id)) continue;
            if (registry.tierOf(id) == 0) return id;
        }
        revert("no tier-zero Operator");
    }

    function _transferGas(uint256 id) internal returns (uint256 used) {
        address owner = collection.ownerOf(id);
        address recipient = makeAddr(string.concat("recipient-", vm.toString(id)));
        address[6] memory touched = [COLLECTION, REGISTRY, LAUNCH_DISTRIBUTOR, FEE_RECEIVER, address(router), VAULT];
        for (uint256 i; i < touched.length; ++i) {
            vm.cool(touched[i]);
        }
        vm.prank(owner);
        uint256 before = gasleft();
        collection.transferFrom(owner, recipient, id);
        used = before - gasleft();
    }

    function _depositWeth(uint256 amount) internal {
        address contributor = makeAddr("contributor");
        vm.deal(contributor, amount);
        vm.startPrank(contributor);
        IForkWeth(WETH).deposit{value: amount}();
        IERC20(WETH).approve(address(router), amount);
        router.addRewards(WETH, amount);
        vm.stopPrank();
    }

    /// @dev Swaps WETH for STATICS and back through the canonical pool, so the pool accrues fees in both assets.
    function _swapBothWays(uint256 wethIn) internal {
        vm.deal(trader, wethIn);
        vm.startPrank(trader);
        IForkWeth(WETH).deposit{value: wethIn}();
        _approve(WETH);
        _approve(STATICS);
        _swap(true, wethIn);
        _swap(false, IERC20(STATICS).balanceOf(trader));
        vm.stopPrank();
    }

    /// @dev Buys at least `amount` STATICS for `account` on the canonical pool.
    function _buyStatics(address account, uint256 amount) internal {
        vm.deal(trader, 1_000 ether);
        vm.startPrank(trader);
        IForkWeth(WETH).deposit{value: 1_000 ether}();
        _approve(WETH);
        uint256 wethIn = 1 ether;
        while (IERC20(STATICS).balanceOf(trader) < amount) {
            _swap(true, wethIn);
            wethIn *= 2;
        }
        IERC20(STATICS).transfer(account, IERC20(STATICS).balanceOf(trader));
        vm.stopPrank();
    }

    function _approve(address token) internal {
        IERC20(token).approve(PERMIT2, type(uint256).max);
        IForkPermit2(PERMIT2).approve(token, UNIVERSAL_ROUTER, type(uint160).max, type(uint48).max);
    }

    function _swap(bool wethForStatics, uint256 amountIn) internal {
        (address tokenIn, address tokenOut) = wethForStatics ? (WETH, STATICS) : (STATICS, WETH);
        ExactInputSingle memory params = ExactInputSingle({
            key: PoolKey(WETH, STATICS, POOL_FEE, POOL_TICK_SPACING, POOL_HOOKS),
            zeroForOne: wethForStatics,
            amountIn: uint128(amountIn),
            amountOutMinimum: 0,
            maxHopSlippage: 0,
            hookData: ""
        });
        bytes[] memory steps = new bytes[](3);
        steps[0] = abi.encode(params);
        steps[1] = abi.encode(tokenIn, amountIn);
        steps[2] = abi.encode(tokenOut, uint256(0));
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(hex"060c0f", steps);
        IForkUniversalRouter(UNIVERSAL_ROUTER).execute(hex"10", inputs, block.timestamp + 1 hours);
    }

    function _assertBacked(address asset) internal view {
        RewardBook memory book = router.rewardBook(asset);
        assertGe(IERC20(asset).balanceOf(address(router)), book.liability, "router balance covers liability");
        assertEq(book.totalAdded, book.totalClaimed + book.liability, "conservation");
    }
}
