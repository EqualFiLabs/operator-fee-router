// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {DiamondCutFacet} from "../../src/diamond/facets/DiamondCutFacet.sol";
import {DiamondLoupeFacet} from "../../src/diamond/facets/DiamondLoupeFacet.sol";
import {GenesisFacet} from "../../src/diamond/facets/GenesisFacet.sol";
import {GovernanceFacet} from "../../src/diamond/facets/GovernanceFacet.sol";
import {OperatorFacet} from "../../src/diamond/facets/OperatorFacet.sol";
import {RewardAssetFacet} from "../../src/diamond/facets/RewardAssetFacet.sol";
import {RewardDepositFacet} from "../../src/diamond/facets/RewardDepositFacet.sol";
import {RouterViewFacet} from "../../src/diamond/facets/RouterViewFacet.sol";
import {OperatorFeeRouterInit} from "../../src/diamond/init/OperatorFeeRouterInit.sol";
import {IDiamondCut} from "../../src/diamond/interfaces/IDiamondCut.sol";
import {IDiamondLoupe} from "../../src/diamond/interfaces/IDiamondLoupe.sol";
import {IOperatorFeeRouterDiamond} from "../../src/diamond/interfaces/IOperatorFeeRouterDiamond.sol";
import {LibDiamond} from "../../src/diamond/libraries/LibDiamond.sol";
import {RouterSelectors} from "../../src/diamond/libraries/RouterSelectors.sol";
import {OperatorFeeRouterDiamond} from "../../src/diamond/OperatorFeeRouterDiamond.sol";
import {FacetCut, FacetCutAction, RegistrationStatus} from "../../src/diamond/shared/RouterTypes.sol";
import {MockERC20} from "../mocks/MockTokens.sol";
import {
    MockActivationRegistry,
    MockFeeReceiver,
    MockGenesisCollection,
    MockGenesisVault
} from "../diamond/mocks/MockStaticsSystem.sol";

/// @dev Reaches the cut logic without going through `DiamondCutFacet`.
contract HalmosLibraryCutFacet {
    function libraryCut(FacetCut[] calldata cuts) external {
        LibDiamond.diamondCut(cuts, address(0), "");
    }
}

/// @dev Bounded symbolic properties of the Router Diamond: the cut boundary, permanent finalization, registration
/// gating and the lazy validity predicate. One Operator is registered by `alice` in setUp.
contract RouterDiamondHalmosTest is Test {
    address internal constant AUTHORITY = address(0xA0);
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);
    address internal constant CAROL = address(0xCA201);
    uint256 internal constant ID = 1;
    uint256 internal constant FRESH_ID = 2;

    MockGenesisVault internal vault;
    MockGenesisCollection internal collection;
    MockActivationRegistry internal registry;
    MockFeeReceiver internal feeReceiver;
    IOperatorFeeRouterDiamond internal router;
    MockERC20 internal token;

    function setUp() public {
        vm.warp(1_000_000);
        vault = new MockGenesisVault();
        collection = new MockGenesisCollection(address(vault));
        registry = new MockActivationRegistry(address(collection));
        collection.bindActivationRegistry(address(registry));
        feeReceiver = new MockFeeReceiver(address(new MockERC20("S", "S")), address(new MockERC20("N", "N")));

        FacetCut[] memory cuts = new FacetCut[](8);
        cuts[0] = FacetCut(address(new DiamondCutFacet()), FacetCutAction.Add, RouterSelectors.diamondCut());
        cuts[1] = FacetCut(address(new DiamondLoupeFacet()), FacetCutAction.Add, RouterSelectors.diamondLoupe());
        cuts[2] = FacetCut(address(new GovernanceFacet()), FacetCutAction.Add, RouterSelectors.governance());
        cuts[3] = FacetCut(address(new RewardAssetFacet()), FacetCutAction.Add, RouterSelectors.rewardAssets());
        cuts[4] = FacetCut(address(new RewardDepositFacet()), FacetCutAction.Add, RouterSelectors.rewardDeposits());
        cuts[5] = FacetCut(address(new OperatorFacet()), FacetCutAction.Add, RouterSelectors.operators());
        cuts[6] = FacetCut(address(new RouterViewFacet()), FacetCutAction.Add, RouterSelectors.views());
        cuts[7] = FacetCut(address(new GenesisFacet()), FacetCutAction.Add, RouterSelectors.genesis());
        bytes memory init = abi.encodeCall(
            OperatorFeeRouterInit.initialize,
            (OperatorFeeRouterInit.InitParams(address(collection), address(feeReceiver), address(0x7EA), 4_000))
        );
        router = IOperatorFeeRouterDiamond(
            address(new OperatorFeeRouterDiamond(AUTHORITY, cuts, address(new OperatorFeeRouterInit()), init))
        );
        registry.proposeConsumer(address(router));
        router.acceptGenesisConsumerRole();

        token = new MockERC20("Reward", "RWD");
        vm.prank(AUTHORITY);
        router.registerRewardAsset(address(token));

        collection.transfer(ID, ALICE);
        registry.activate(ID, 2);
        collection.transfer(FRESH_ID, BOB);
        vm.warp(block.timestamp + 6 hours);
        vm.prank(ALICE);
        router.registerOperator(ID);

        token.mint(address(this), 1_000 ether);
        token.approve(address(router), 1_000 ether);
        router.addRewards(address(token), 1_000 ether);
    }

    // ---------------------------------------------------------------------
    // Cut boundary and finalization
    // ---------------------------------------------------------------------

    function check_OnlyAuthorityCanCut(address caller, address facet, bytes4 selector, uint8 action) public {
        vm.assume(caller != AUTHORITY);
        vm.prank(caller);
        (bool ok,) = address(router)
            .call(abi.encodeCall(IDiamondCut.diamondCut, (_cut(facet, selector, action), address(0), "")));
        assert(!ok);
    }

    function check_TheDiamondIsNeverItsOwnFacet(bytes4 selector, bool replace) public {
        vm.prank(AUTHORITY);
        (bool ok,) = address(router)
            .call(
                abi.encodeCall(
                    IDiamondCut.diamondCut, (_cut(address(router), selector, replace ? 1 : 0), address(0), "")
                )
            );
        assert(!ok);
    }

    /// @dev Whatever selector governance removes, the loupe, `diamondCut` and `finalize` stay routed, and removing
    /// one of them reverts. The ERC-165 flags are written only by the initializer, so a routed loupe keeps them
    /// accurate. The flags themselves are asserted in `DiamondLifecycle.t.sol`: Halmos 0.3.3 reads the initializer's
    /// `bytes4`-keyed mapping entries as zero even straight after setUp, so asserting them here would fail on every
    /// path.
    function check_RemovalKeepsRequiredSelectors(bytes4 selector) public {
        vm.prank(AUTHORITY);
        (bool ok,) = address(router)
            .call(abi.encodeCall(IDiamondCut.diamondCut, (_cut(address(0), selector, 2), address(0), "")));
        // Unrolled: the runner's loop bound is 4 and there are seven required selectors.
        _assertStillRouted(IDiamondLoupe.facets.selector, selector, ok);
        _assertStillRouted(IDiamondLoupe.facetFunctionSelectors.selector, selector, ok);
        _assertStillRouted(IDiamondLoupe.facetAddresses.selector, selector, ok);
        _assertStillRouted(IDiamondLoupe.facetAddress.selector, selector, ok);
        _assertStillRouted(router.supportsInterface.selector, selector, ok);
        _assertStillRouted(IDiamondCut.diamondCut.selector, selector, ok);
        _assertStillRouted(router.finalize.selector, selector, ok);
    }

    function _assertStillRouted(bytes4 required, bytes4 removed, bool removalSucceeded) private view {
        assert(router.facetAddress(required) != address(0));
        if (removed == required) assert(!removalSucceeded);
    }

    function check_FinalizationIsPermanent(address facet, bytes4 selector, uint8 action, address init) public {
        vm.prank(AUTHORITY);
        router.finalize();
        vm.prank(AUTHORITY);
        (bool ok,) =
            address(router).call(abi.encodeCall(IDiamondCut.diamondCut, (_cut(facet, selector, action), init, "")));
        assert(!ok);
        vm.prank(AUTHORITY);
        (ok,) = address(router).call(abi.encodeCall(router.finalize, ()));
        assert(!ok);
        assert(router.finalized());
    }

    /// @dev A facet installed before finalization that calls the cut library directly cannot cut afterwards.
    function check_FinalizationStopsCutsThroughTheLibrary(address facet, bytes4 selector, uint8 action) public {
        bytes4[] memory selectors = new bytes4[](1);
        selectors[0] = HalmosLibraryCutFacet.libraryCut.selector;
        FacetCut[] memory install = new FacetCut[](1);
        install[0] = FacetCut(address(new HalmosLibraryCutFacet()), FacetCutAction.Add, selectors);
        vm.prank(AUTHORITY);
        router.diamondCut(install, address(0), "");
        vm.prank(AUTHORITY);
        router.finalize();

        (bool ok,) =
            address(router).call(abi.encodeCall(HalmosLibraryCutFacet.libraryCut, (_cut(facet, selector, action))));
        assert(!ok);
    }

    function check_FinalizationChangesOnlyTheLatch(bytes4 selector) public {
        address routedBefore = router.facetAddress(selector);
        uint256 weightBefore = router.totalEffectiveWeight();
        uint256 pendingBefore = router.pendingOperatorRewards(ID, address(token));
        uint64 delayBefore = router.maturityDelay();
        vm.prank(AUTHORITY);
        router.finalize();
        assert(router.facetAddress(selector) == routedBefore);
        assert(router.totalEffectiveWeight() == weightBefore);
        assert(router.pendingOperatorRewards(ID, address(token)) == pendingBefore);
        assert(router.maturityDelay() == delayBefore);
        assert(router.authority() == AUTHORITY);
    }

    function check_RenounceRequiresFinalization(bool finalizeFirst) public {
        if (finalizeFirst) {
            vm.prank(AUTHORITY);
            router.finalize();
        }
        vm.prank(AUTHORITY);
        (bool ok,) = address(router).call(abi.encodeCall(router.renounceAuthority, ()));
        assert(ok == finalizeFirst);
        assert((router.authority() == address(0)) == finalizeFirst);
    }

    // ---------------------------------------------------------------------
    // Registration gating
    // ---------------------------------------------------------------------

    function check_OnlyTheOwnerCanRegister(address caller) public {
        vm.assume(caller != BOB);
        vm.prank(caller);
        (bool ok,) = address(router).call(abi.encodeCall(router.registerOperator, (FRESH_ID)));
        assert(!ok);
        assert(router.effectiveWeight(FRESH_ID) == 0);
    }

    function check_RegistrationWaitsForMaturity(uint32 elapsed) public {
        collection.transfer(FRESH_ID, CAROL);
        uint256 transferredAt = block.timestamp;
        vm.warp(transferredAt + elapsed);
        vm.prank(CAROL);
        (bool ok,) = address(router).call(abi.encodeCall(router.registerOperator, (FRESH_ID)));
        assert(ok == (elapsed >= 6 hours));
    }

    function check_VaultInventoryNeverRegisters(uint32 elapsed) public {
        collection.transfer(FRESH_ID, address(vault));
        vm.warp(block.timestamp + elapsed);
        vm.prank(address(vault));
        (bool ok,) = address(router).call(abi.encodeCall(router.registerOperator, (FRESH_ID)));
        assert(!ok);
    }

    function check_RegistrationRequiresTracking(bool consumerActive) public {
        if (!consumerActive) registry.setActiveConsumer(address(0));
        vm.prank(BOB);
        (bool ok,) = address(router).call(abi.encodeCall(router.registerOperator, (FRESH_ID)));
        assert(ok == consumerActive);
    }

    // ---------------------------------------------------------------------
    // Lazy validity
    // ---------------------------------------------------------------------

    /// @dev Every combination of sale, round trip, activation, multiplier override and the consumer role moving away
    /// before the transfers.
    function check_ValidityPredicate(
        bool sold,
        bool roundTrip,
        bool upgraded,
        bool overridden,
        uint16 overrideBps,
        bool trackingDown
    ) public {
        if (trackingDown) registry.setActiveConsumer(address(0));
        if (upgraded) registry.activate(ID, 3);
        if (roundTrip) {
            collection.transfer(ID, CAROL);
            collection.transfer(ID, ALICE);
        }
        if (sold) collection.transfer(ID, BOB);
        if (overridden) {
            vm.assume(overrideBps >= 10_000 && overrideBps <= 12_500);
            registry.setMultiplierOverride(ID, overrideBps);
        }

        uint16 live = registry.multiplierBps(ID);
        bool expectedValid = !sold && (trackingDown || !roundTrip) && live >= 11_000;
        bool valid = router.registrationStatus(ID) == RegistrationStatus.Valid;
        assert(valid == expectedValid);
    }

    /// @dev Whatever happened to the Operator, a claim either pays its current owner-registrant or pays nothing.
    function check_StaleRegistrationIsNeverPaid(bool sold, bool roundTrip, bool trackingDown, address caller) public {
        if (trackingDown) registry.setActiveConsumer(address(0));
        if (roundTrip) {
            collection.transfer(ID, CAROL);
            collection.transfer(ID, ALICE);
        }
        if (sold) collection.transfer(ID, BOB);
        bool validBefore = router.registrationStatus(ID) == RegistrationStatus.Valid;

        uint256 routerBefore = token.balanceOf(address(router));
        vm.prank(caller);
        (bool ok,) = address(router).call(abi.encodeCall(router.claimOperatorRewards, (ID, address(token), caller)));
        if (ok && token.balanceOf(address(router)) != routerBefore) {
            assert(validBefore);
            assert(caller == ALICE);
        }
    }

    function check_ClaimsSurviveTrackingOutage(bool consumerCleared) public {
        registry.setActiveConsumer(consumerCleared ? address(0) : address(0xC0FFEE));
        uint256 pending = router.pendingOperatorRewards(ID, address(token));
        vm.prank(ALICE);
        uint256 paid = router.claimOperatorRewards(ID, address(token), ALICE);
        assert(paid == pending);
        // Weight 11,000 does not divide the deposit exactly; index rounding leaves one unit of dust.
        assert(paid <= 1_000 ether && paid >= 1_000 ether - 1);
        assert(token.balanceOf(ALICE) == paid);
    }

    function _cut(address facet, bytes4 selector, uint8 action) private pure returns (FacetCut[] memory cuts) {
        bytes4[] memory selectors = new bytes4[](1);
        selectors[0] = selector;
        cuts = new FacetCut[](1);
        cuts[0] = FacetCut(facet, FacetCutAction(action % 3), selectors);
    }
}
