// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {IOperatorFeeRouterDiamond} from "../../../src/diamond/interfaces/IOperatorFeeRouterDiamond.sol";
import {LibRewards} from "../../../src/diamond/libraries/LibRewards.sol";
import {LibRouterStorage} from "../../../src/diamond/libraries/LibRouterStorage.sol";
import {RegistrationStatus, RewardBook, SyncResult} from "../../../src/diamond/shared/RouterTypes.sol";
import {MockERC20} from "../../mocks/MockTokens.sol";
import {RouterFixture} from "../Fixture.sol";
import {MockActivationRegistry, MockGenesisCollection, MockRoleAuthority} from "../mocks/MockStaticsSystem.sol";

contract RouterHandler is Test {
    uint256 public constant OPERATORS = 6;
    uint256 public constant ASSETS = 3;

    IOperatorFeeRouterDiamond internal immutable router;
    MockGenesisCollection internal immutable collection;
    MockActivationRegistry internal immutable registry;
    address internal immutable authority;
    address internal immutable vault;

    MockERC20[ASSETS] internal tokens;
    address[4] internal holders;

    mapping(address asset => uint256 indexRay) public lastIndex;
    bool public indexDecreased;
    bool public stalePaid;
    uint256 public calls;
    uint256 public registrations;
    uint256 public forfeitures;
    uint256 public paidClaims;

    constructor(
        IOperatorFeeRouterDiamond router_,
        MockGenesisCollection collection_,
        MockActivationRegistry registry_,
        address authority_,
        address vault_,
        MockERC20[ASSETS] memory tokens_
    ) {
        router = router_;
        collection = collection_;
        registry = registry_;
        authority = authority_;
        vault = vault_;
        tokens = tokens_;
        holders = [makeAddr("holder-a"), makeAddr("holder-b"), makeAddr("holder-c"), vault_];
    }

    function token(uint256 index) external view returns (MockERC20) {
        return tokens[index];
    }

    function transfer(uint256 idSeed, uint256 holderSeed) external {
        _step();
        collection.transfer(_id(idSeed), holders[holderSeed % holders.length]);
    }

    function roundTrip(uint256 idSeed, uint256 holderSeed) external {
        _step();
        uint256 id = _id(idSeed);
        address owner = collection.ownerOf(id);
        collection.transfer(id, holders[holderSeed % holders.length]);
        collection.transfer(id, owner);
    }

    function activate(uint256 idSeed, uint8 tierSeed) external {
        _step();
        uint256 id = _id(idSeed);
        uint8 tier = registry.tierOf(id);
        if (tier == 5) return;
        registry.activate(id, uint8(bound(tierSeed, tier + 1, 5)));
    }

    function register(uint256 idSeed) external {
        _step();
        uint256 id = _id(idSeed);
        vm.prank(collection.ownerOf(id));
        try router.registerOperator(id) {
            ++registrations;
        } catch {}
    }

    function sync(uint256 idSeed) external {
        _step();
        if (router.syncOperator(_id(idSeed)) == SyncResult.Forfeited) ++forfeitures;
    }

    function deposit(uint256 assetSeed, uint96 rawAmount) external {
        _step();
        MockERC20 asset = tokens[assetSeed % ASSETS];
        if (!router.rewardAssetEnabled(address(asset)) || router.totalEffectiveWeight() == 0) return;
        uint256 room = router.MAX_OUTSTANDING_REWARD_UNITS() - router.rewardBook(address(asset)).liability;
        if (room == 0) return;
        uint256 amount = bound(rawAmount, 1, room < 1e30 ? room : 1e30);
        asset.mint(address(this), amount);
        asset.approve(address(router), amount);
        router.addRewards(address(asset), amount);
    }

    function claim(uint256 idSeed, uint256 assetSeed) external {
        _step();
        uint256 id = _id(idSeed);
        MockERC20 asset = tokens[assetSeed % ASSETS];
        (address owner,, uint16 weight) = router.registrationOf(id);
        if (weight == 0 || !router.isRewardAsset(address(asset))) return;
        RegistrationStatus status = router.registrationStatus(id);
        if (status == RegistrationStatus.Valid && router.pendingOperatorRewards(id, address(asset)) == 0) return;
        address caller = status == RegistrationStatus.Valid ? owner : address(this);
        uint256 before = asset.balanceOf(caller);
        vm.prank(caller);
        uint256 paid = router.claimOperatorRewards(id, address(asset), caller);
        if (status != RegistrationStatus.Valid && (paid != 0 || asset.balanceOf(caller) != before)) stalePaid = true;
        if (paid != 0) ++paidClaims;
    }

    function redistributeHeld(uint256 assetSeed) external {
        _step();
        MockERC20 asset = tokens[assetSeed % ASSETS];
        (uint256 held, uint256 remainder) = router.heldForfeiture(address(asset));
        if (!router.isRewardAsset(address(asset)) || (held == 0 && remainder == 0)) return;
        if (router.totalEffectiveWeight() == 0) return;
        router.redistributeHeldForfeiture(address(asset));
    }

    function toggle(uint256 assetSeed, bool enabled) external {
        _step();
        MockERC20 asset = tokens[assetSeed % ASSETS];
        if (!router.isRewardAsset(address(asset))) return;
        vm.prank(authority);
        router.setRewardAssetEnabled(address(asset), enabled);
    }

    function deregister(uint256 assetSeed) external {
        _step();
        MockERC20 asset = tokens[assetSeed % ASSETS];
        if (!router.isRewardAsset(address(asset))) return;
        vm.startPrank(authority);
        router.setRewardAssetEnabled(address(asset), false);
        router.deregisterRewardAsset(address(asset));
        vm.stopPrank();
    }

    function donateAndRecover(uint256 assetSeed, uint96 rawAmount) external {
        _step();
        MockERC20 asset = tokens[assetSeed % ASSETS];
        asset.mint(address(router), bound(rawAmount, 1, 1e24));
        uint256 surplus = router.availableSurplus(address(asset));
        vm.prank(authority);
        router.recoverSurplus(address(asset), authority, surplus);
    }

    function wait(uint32 seconds_) external {
        _step();
        vm.warp(block.timestamp + bound(seconds_, 1, 2 days));
    }

    function _step() private {
        ++calls;
        for (uint256 i; i < ASSETS; ++i) {
            address asset = address(tokens[i]);
            uint256 indexRay = router.rewardBook(asset).indexRay;
            if (indexRay < lastIndex[asset]) indexDecreased = true;
            lastIndex[asset] = indexRay;
        }
    }

    function _id(uint256 seed) private pure returns (uint256) {
        return seed % OPERATORS + 1;
    }
}

/// @dev Properties 1-4, 5, 11-13 and 16 of the design under random lifecycles.
contract RouterInvariantTest is RouterFixture {
    RouterHandler internal handler;

    function setUp() public override {
        super.setUp();
        MockERC20[3] memory tokens;
        for (uint256 i; i < 3; ++i) {
            tokens[i] = _newToken();
        }
        handler = new RouterHandler(router, collection, registry, address(authority), address(vault), tokens);
        // Seed some ownership so registrations can happen.
        for (uint256 id = 1; id <= 4; ++id) {
            collection.transfer(id, makeAddr(id % 2 == 0 ? "holder-a" : "holder-b"));
        }
        targetContract(address(handler));
    }

    function invariant_SolvencyAndConservation() public view {
        for (uint256 i; i < 3; ++i) {
            address asset = address(handler.token(i));
            RewardBook memory book = router.rewardBook(asset);
            assertGe(MockERC20(asset).balanceOf(address(router)), book.liability, "solvency");
            assertEq(book.totalAdded, book.totalClaimed + book.liability + router.expiredRewards(asset), "conservation");
            if (router.isRewardAssetDeregistered(asset)) assertEq(book.liability, 0);
        }
    }

    function invariant_NoOverCredit() public view {
        for (uint256 i; i < 3; ++i) {
            address asset = address(handler.token(i));
            if (!router.isRewardAsset(asset)) continue;
            RewardBook memory book = router.rewardBook(asset);
            uint256 owed = book.heldForfeiture;
            for (uint256 id = 1; id <= handler.OPERATORS(); ++id) {
                owed += _rawEntitlement(id, asset, book.indexRay);
            }
            assertLe(owed, book.liability, "entitlements exceed liability");
        }
    }

    function invariant_TotalWeightIsSumOfRegistrations() public view {
        uint256 sum;
        for (uint256 id = 1; id <= handler.OPERATORS(); ++id) {
            sum += router.effectiveWeight(id);
        }
        assertEq(router.totalEffectiveWeight(), sum);
    }

    /// @dev Deterministic walk over the handler proving the random runs can reach registrations, forfeitures and
    /// paid claims rather than passing vacuously.
    function test_HandlerReachesEveryLifecycleStage() public {
        for (uint256 i; i < 400; ++i) {
            uint256 seed = uint256(keccak256(abi.encode(i)));
            uint256 action = seed % 9;
            if (action == 0) handler.transfer(seed >> 8, seed >> 16);
            else if (action == 1) handler.roundTrip(seed >> 8, seed >> 16);
            else if (action == 2) handler.activate(seed >> 8, uint8(seed >> 16));
            else if (action == 3 || action == 4) handler.register(seed >> 8);
            else if (action == 5) handler.deposit(seed >> 8, uint96(seed >> 16));
            else if (action == 6) handler.claim(seed >> 8, seed >> 16);
            else if (action == 7) handler.sync(seed >> 8);
            else handler.wait(uint32(seed >> 8));
        }
        assertGt(handler.registrations(), 0, "registrations");
        assertGt(handler.forfeitures(), 0, "forfeitures");
        assertGt(handler.paidClaims(), 0, "paid claims");
        invariant_SolvencyAndConservation();
        invariant_NoOverCredit();
        invariant_TotalWeightIsSumOfRegistrations();
        invariant_MonotoneIndexesAndNoStalePayout();
    }

    function invariant_MonotoneIndexesAndNoStalePayout() public view {
        assertFalse(handler.indexDecreased(), "index decreased");
        assertFalse(handler.stalePaid(), "stale registration paid");
        assertLe(router.rewardAssetCount(), 64);
    }

    /// @dev Reads accrued + unsettled at stored weight straight from storage, whatever the registration's status.
    function _rawEntitlement(uint256 id, address asset, uint256 indexRay) private view returns (uint256) {
        (,, uint16 weight) = router.registrationOf(id);
        bytes32 outer = keccak256(abi.encode(id, uint256(LibRouterStorage.ROUTER_STORAGE_SLOT) + 11));
        bytes32 slot = keccak256(abi.encode(asset, outer));
        uint256 checkpointRay = uint256(vm.load(address(router), slot));
        uint256 packed = uint256(vm.load(address(router), bytes32(uint256(slot) + 1)));
        uint256 remainderRay = uint128(packed);
        uint256 accrued = packed >> 128;
        if (weight == 0) return accrued;
        (uint256 newlyAccrued,) = LibRewards.settlementDelta(weight, indexRay - checkpointRay, remainderRay);
        return accrued + newlyAccrued;
    }
}
