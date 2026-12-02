// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {DiamondCutFacet} from "../../../src/diamond/facets/DiamondCutFacet.sol";
import {DiamondLoupeFacet} from "../../../src/diamond/facets/DiamondLoupeFacet.sol";
import {GovernanceFacet} from "../../../src/diamond/facets/GovernanceFacet.sol";
import {OperatorFacet} from "../../../src/diamond/facets/OperatorFacet.sol";
import {RewardAssetFacet} from "../../../src/diamond/facets/RewardAssetFacet.sol";
import {RewardDepositFacet} from "../../../src/diamond/facets/RewardDepositFacet.sol";
import {RouterViewFacet} from "../../../src/diamond/facets/RouterViewFacet.sol";
import {OperatorFeeRouterInit} from "../../../src/diamond/init/OperatorFeeRouterInit.sol";
import {IOperatorFeeRouterDiamond} from "../../../src/diamond/interfaces/IOperatorFeeRouterDiamond.sol";
import {IRouterErrors} from "../../../src/diamond/interfaces/IRouterErrors.sol";
import {RouterSelectors} from "../../../src/diamond/libraries/RouterSelectors.sol";
import {OperatorFeeRouterDiamond} from "../../../src/diamond/OperatorFeeRouterDiamond.sol";
import {FacetCut, FacetCutAction, RegistrationStatus, SyncResult} from "../../../src/diamond/shared/RouterTypes.sol";
import {MockERC20} from "../../mocks/MockTokens.sol";

interface IForkCollection {
    function ownerOf(uint256 id) external view returns (address);
    function transferFrom(address from, address to, uint256 id) external;
    function approve(address to, uint256 id) external;
}

interface IForkRegistry {
    function owner() external view returns (address);
    function activeConsumer() external view returns (address);
    function proposeConsumer(address consumer) external;
    function acceptConsumer() external;
    function tierOf(uint256 id) external view returns (uint8);
    function multiplierBps(uint256 id) external view returns (uint16);
}

/// @dev Stands in for the Statics Diamond's transfer tracking: it becomes the live registry's consumer on the fork
/// and records nonces exactly as the Statics transfer hook does.
contract ForkTransferTracker {
    address public immutable genesisCollection;
    address public immutable genesisRecoveryVault;
    uint64 public genesisTransferTrackingStartedAt;
    mapping(uint256 id => uint64 nonce) private _nonce;
    mapping(uint256 id => uint64 at) private _lastTransferAt;

    constructor(address collection, address vault) {
        genesisCollection = collection;
        genesisRecoveryVault = vault;
    }

    function acceptConsumer(IForkRegistry registry) external {
        registry.acceptConsumer();
        genesisTransferTrackingStartedAt = uint64(block.timestamp);
    }

    function onGenesisTransition(uint256 id, address previousOwner, address nextOwner, uint16, uint16) external {
        if (previousOwner == nextOwner) return;
        ++_nonce[id];
        _lastTransferAt[id] = uint64(block.timestamp);
    }

    function genesisTransferState(uint256 id) external view returns (uint64, uint64) {
        return (_nonce[id], _lastTransferAt[id]);
    }
}

/// @dev Runs the Diamond router against the live Statics collection, registry and vault on a pinned fork.
contract RouterDiamondForkTest is Test {
    uint256 internal constant PINNED_BLOCK = 56_931_136;
    address internal constant OPERATOR_COLLECTION = 0xad5E9F96A91D1A6F550580b157af2068A0e8F0BE;
    address internal constant ACTIVATION_REGISTRY = 0xfC62e99CaE93878f83801f3d6Bb4f1762E720B30;
    address internal constant OPERATOR_VAULT = 0x8AAAF9a22f439589987B8f1e69d79ca4f648C297;
    bytes32 internal constant OPERATOR_COLLECTION_CODE_HASH =
        0x4999fbcee14596c8105be151c80a8f7f2ae2c75e48d869cd8f4003a59f7f8085;
    bytes32 internal constant ACTIVATION_REGISTRY_CODE_HASH =
        0xfcbf8ede9f8f15ff097f344c24d0751d9a23d7b49856e16066ab44caa635bffa;

    IForkCollection internal collection = IForkCollection(OPERATOR_COLLECTION);
    IForkRegistry internal registry = IForkRegistry(ACTIVATION_REGISTRY);
    ForkTransferTracker internal tracker;
    IOperatorFeeRouterDiamond internal router;
    MockERC20 internal reward;
    address internal authority = makeAddr("fork-authority");

    function setUp() public {
        if (!vm.envExists("ROBINHOOD_MAINNET")) {
            vm.skip(true, "ROBINHOOD_MAINNET is not configured");
            return;
        }
        vm.createSelectFork(vm.envString("ROBINHOOD_MAINNET"), PINNED_BLOCK);
        assertEq(block.chainid, 4_663);
        assertEq(OPERATOR_COLLECTION.codehash, OPERATOR_COLLECTION_CODE_HASH);
        assertEq(ACTIVATION_REGISTRY.codehash, ACTIVATION_REGISTRY_CODE_HASH);

        tracker = new ForkTransferTracker(OPERATOR_COLLECTION, OPERATOR_VAULT);
        vm.prank(registry.owner());
        registry.proposeConsumer(address(tracker));
        tracker.acceptConsumer(registry);
        assertEq(registry.activeConsumer(), address(tracker));

        router = _deploy();
        reward = new MockERC20("Fork Reward", "FRWD");
        vm.prank(authority);
        router.registerRewardAsset(address(reward));
        vm.warp(block.timestamp + 6 hours);
    }

    function testFork_InitializationValidatesLiveStatics() public view {
        assertEq(router.operatorCollection(), OPERATOR_COLLECTION);
        assertEq(router.activationRegistry(), ACTIVATION_REGISTRY);
        assertEq(router.operatorVault(), OPERATOR_VAULT);
        assertTrue(router.transferTrackingAvailable());
    }

    function testFork_RegistrationSaleRoundTripAndVaultReturn() public {
        address ownerOne = collection.ownerOf(1);
        address ownerTwo = collection.ownerOf(2);
        assertEq(registry.multiplierBps(1), 12_500);
        assertEq(registry.multiplierBps(2), 10_000);

        // Approval does not confer registration rights.
        address approved = makeAddr("approved");
        vm.prank(ownerOne);
        collection.approve(approved, 1);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.NotOperatorOwner.selector, 1, approved, ownerOne));
        vm.prank(approved);
        router.registerOperator(1);

        vm.prank(ownerOne);
        router.registerOperator(1);
        vm.prank(ownerTwo);
        router.registerOperator(2);
        assertEq(router.totalEffectiveWeight(), 22_500);
        _deposit(225 ether);
        assertEq(router.pendingOperatorRewards(1, address(reward)), 125 ether);
        assertEq(router.pendingOperatorRewards(2, address(reward)), 100 ether);

        // A real sale resets the tier and bumps the nonce; the old owner's accrual goes to operator 2.
        address buyer = makeAddr("buyer");
        vm.prank(ownerOne);
        collection.transferFrom(ownerOne, buyer, 1);
        assertEq(registry.tierOf(1), 0);
        assertEq(uint8(router.registrationStatus(1)), uint8(RegistrationStatus.Stale));
        vm.prank(ownerOne);
        assertEq(router.claimOperatorRewards(1, address(reward), ownerOne), 0);
        assertEq(router.pendingOperatorRewards(2, address(reward)), 225 ether);

        // The buyer must wait out maturity.
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.OperatorNotMature.selector, 1, block.timestamp + 6 hours));
        vm.prank(buyer);
        router.registerOperator(1);
        vm.warp(block.timestamp + 6 hours);
        vm.prank(buyer);
        router.registerOperator(1);

        // A round trip with an unactivated token is caught by the nonce alone.
        address friend = makeAddr("friend");
        vm.startPrank(ownerTwo);
        collection.transferFrom(ownerTwo, friend, 2);
        vm.stopPrank();
        vm.prank(friend);
        collection.transferFrom(friend, ownerTwo, 2);
        assertEq(collection.ownerOf(2), ownerTwo);
        assertEq(uint8(router.syncOperator(2)), uint8(SyncResult.Forfeited));
        (uint256 held,) = router.heldForfeiture(address(reward));
        assertEq(held, 0, "buyer's registration received the forfeiture");
        assertEq(router.pendingOperatorRewards(1, address(reward)), 225 ether);

        // Returning an Operator to the vault invalidates it, and vault inventory can never register.
        vm.prank(buyer);
        collection.transferFrom(buyer, OPERATOR_VAULT, 1);
        assertEq(uint8(router.registrationStatus(1)), uint8(RegistrationStatus.Stale));
        router.syncOperator(1);
        assertEq(router.totalEffectiveWeight(), 0);
        (held,) = router.heldForfeiture(address(reward));
        assertEq(held, 225 ether);
        vm.warp(block.timestamp + 6 hours);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.VaultCannotRegister.selector, 1));
        vm.prank(OPERATOR_VAULT);
        router.registerOperator(1);
        assertEq(router.rewardBook(address(reward)).liability, 225 ether);
    }

    function _deposit(uint256 amount) private {
        reward.mint(address(this), amount);
        reward.approve(address(router), amount);
        router.addRewards(address(reward), amount);
    }

    function _deploy() private returns (IOperatorFeeRouterDiamond) {
        FacetCut[] memory cuts = new FacetCut[](7);
        cuts[0] = FacetCut(address(new DiamondCutFacet()), FacetCutAction.Add, RouterSelectors.diamondCut());
        cuts[1] = FacetCut(address(new DiamondLoupeFacet()), FacetCutAction.Add, RouterSelectors.diamondLoupe());
        cuts[2] = FacetCut(address(new GovernanceFacet()), FacetCutAction.Add, RouterSelectors.governance());
        cuts[3] = FacetCut(address(new RewardAssetFacet()), FacetCutAction.Add, RouterSelectors.rewardAssets());
        cuts[4] = FacetCut(address(new RewardDepositFacet()), FacetCutAction.Add, RouterSelectors.rewardDeposits());
        cuts[5] = FacetCut(address(new OperatorFacet()), FacetCutAction.Add, RouterSelectors.operators());
        cuts[6] = FacetCut(address(new RouterViewFacet()), FacetCutAction.Add, RouterSelectors.views());
        bytes memory init = abi.encodeCall(
            OperatorFeeRouterInit.initialize,
            (OperatorFeeRouterInit.InitParams(
                    OPERATOR_COLLECTION, ACTIVATION_REGISTRY, OPERATOR_VAULT, address(tracker)
                ))
        );
        return IOperatorFeeRouterDiamond(
            address(new OperatorFeeRouterDiamond(authority, cuts, address(new OperatorFeeRouterInit()), init))
        );
    }
}
