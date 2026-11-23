// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {OperatorFeeRouter} from "../src/OperatorFeeRouter.sol";
import {OperatorFeeRouterV2} from "../src/OperatorFeeRouterV2.sol";
import {MockActivationRegistry, MockAuthority, MockOperatorCollection, MockVault} from "./mocks/MockOperatorSystem.sol";
import {MockERC20} from "./mocks/MockTokens.sol";

contract TransitionCollection is MockOperatorCollection {
    address public protocol;

    constructor(address vault_) MockOperatorCollection(vault_) {}

    function setProtocol(address value) external {
        protocol = value;
    }
}

contract TransitionRegistry is MockActivationRegistry {
    address public activeConsumer;

    constructor(address collection) MockActivationRegistry(collection) {}

    function setConsumer(address value) external {
        activeConsumer = value;
    }
}

contract TransitionSource {
    struct TransferState {
        uint64 nonce;
        uint64 timestamp;
    }

    TransitionCollection public immutable collection;
    TransitionRegistry public immutable registry;
    uint64 public immutable genesisTransferTrackingStartedAt;
    OperatorFeeRouterV2 public genesisOperatorFeeRouter;
    mapping(uint256 => TransferState) public genesisTransferState;

    constructor(TransitionCollection collection_, TransitionRegistry registry_) {
        collection = collection_;
        registry = registry_;
        genesisTransferTrackingStartedAt = uint64(block.timestamp);
    }

    function genesisCollection() external view returns (address) {
        return address(collection);
    }

    function genesisRecoveryVault() external view returns (address) {
        return collection.vault();
    }

    function bind(OperatorFeeRouterV2 router) external {
        genesisOperatorFeeRouter = router;
    }

    function transition(uint256 id, address nextOwner, uint16 nextMultiplier) external {
        address previousOwner = collection.ownerOf(id);
        uint16 previousMultiplier = registry.multiplierBps(id);
        TransferState storage state = genesisTransferState[id];
        if (previousOwner != nextOwner) {
            state.nonce++;
            state.timestamp = uint64(block.timestamp);
        }
        genesisOperatorFeeRouter.onOperatorTransition(
            id, previousOwner, nextOwner, previousMultiplier, nextMultiplier, state.nonce
        );
        collection.setOwner(id, nextOwner);
        registry.setMultiplier(id, nextMultiplier);
    }
}

contract UnavailableRewardToken is MockERC20 {
    bool private _unavailable;

    constructor() MockERC20("Reward", "RWD") {}

    function makeUnavailable() external {
        _unavailable = true;
    }

    function balanceOf(address account) public view override returns (uint256) {
        require(!_unavailable, "unavailable");
        return super.balanceOf(account);
    }
}

abstract contract OperatorFeeRouterV2Fixture is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);
    address internal constant CAROL = address(0xCA401);

    address internal vault;
    address internal authority;
    TransitionCollection internal collection;
    TransitionRegistry internal registry;
    TransitionSource internal source;
    OperatorFeeRouterV2 internal router;

    function setUp() public virtual {
        vm.warp(100);
        authority = address(new MockAuthority());
        vault = address(new MockVault());
        collection = new TransitionCollection(vault);
        registry = new TransitionRegistry(address(collection));
        collection.bindActivationRegistry(address(registry));
        collection.setOwner(1, ALICE);
        collection.setOwner(2, BOB);
        collection.setOwner(3, CAROL);
        source = new TransitionSource(collection, registry);
        collection.setProtocol(address(source));
        registry.setConsumer(address(source));
        router = new OperatorFeeRouterV2(address(collection), address(registry), vault, authority, address(source));
        vm.warp(101);
    }

    function _bootstrap() internal {
        source.bind(router);
        while (router.nextOperatorId() <= router.LAST_OPERATOR_ID()) {
            router.bootstrapOperators(router.MAX_BOOTSTRAP_BATCH());
        }
        router.finalizeBootstrap();
    }

    function _newReward() internal returns (MockERC20 token) {
        token = new MockERC20("Reward", "RWD");
        _register(token);
    }

    function _register(MockERC20 token) internal {
        vm.prank(authority);
        router.registerRewardAsset(address(token));
    }

    function _deposit(MockERC20 token, uint256 amount) internal {
        token.mint(address(this), amount);
        token.approve(address(router), amount);
        router.addRewards(address(token), amount);
    }
}

contract OperatorFeeRouterV2Test is OperatorFeeRouterV2Fixture {
    function testBootstrapRequiresBindingAndTracksBothSidesOfTheCursor() public {
        vm.expectRevert(OperatorFeeRouterV2.GenesisTrackingUnavailable.selector);
        router.bootstrapOperators(1);
        source.bind(router);
        router.bootstrapOperators(1);
        assertEq(router.totalEffectiveWeight(), 10_000);
        source.transition(1, vault, 10_000);
        source.transition(2, ALICE, 10_000);
        assertEq(router.totalEffectiveWeight(), 0);
        router.bootstrapOperators(2);
        assertEq(router.totalEffectiveWeight(), 10_000);
        assertEq(router.syncedTransferNonce(1), 1);
        assertEq(router.syncedTransferNonce(2), 1);
        assertEq(router.syncedOwner(2), ALICE);
        assertEq(uint8(router.syncOperator(2)), uint8(OperatorFeeRouter.SyncKind.Noop));
        vm.warp(102);
        assertEq(uint8(router.syncOperator(2)), uint8(OperatorFeeRouter.SyncKind.Enrollment));
        assertEq(router.totalEffectiveWeight(), 20_000);
    }

    function testTransfersRemoveWeightAndEnrollmentOnlyEarnsFutureRewards() public {
        _bootstrap();
        MockERC20 token = _newReward();
        _deposit(token, 90 ether);

        source.transition(1, vault, 10_000);
        assertEq(router.totalEffectiveWeight(), 20_000);
        assertEq(router.pendingOperatorRewards(2, address(token)), 45 ether);
        _deposit(token, 20 ether);

        source.transition(1, ALICE, 10_000);
        assertEq(router.syncedTransferNonce(1), 2);
        (uint256 eligibleAt, bool enrolled) = router.operatorEligibility(1);
        assertEq(eligibleAt, 102);
        assertFalse(enrolled);
        assertEq(uint8(router.syncOperator(1)), uint8(OperatorFeeRouter.SyncKind.Noop));
        assertEq(router.pendingOperatorRewards(1, address(token)), 0);
        source.transition(1, ALICE, 11_000);
        assertEq(router.totalEffectiveWeight(), 20_000);

        vm.warp(102);
        vm.prank(ALICE);
        assertEq(router.claimOperatorRewards(1, address(token), ALICE), 0);
        assertEq(router.totalEffectiveWeight(), 31_000);
        _deposit(token, 31 ether);
        assertEq(router.pendingOperatorRewards(1, address(token)), 11 ether);
        source.transition(1, ALICE, 12_000);
        assertEq(router.syncedTransferNonce(1), 2);
        assertEq(router.totalEffectiveWeight(), 32_000);
        _deposit(token, 32 ether);
        vm.prank(ALICE);
        assertEq(router.claimOperatorRewards(1, address(token), ALICE), 23 ether);
        assertEq(router.pendingOperatorRewards(2, address(token)), 75 ether);
    }

    function testWeightlessForfeitureQueuesAndLaterFlushExcludesTheOrigin() public {
        _bootstrap();
        MockERC20 token = _newReward();
        source.transition(2, vault, 10_000);
        source.transition(3, vault, 10_000);
        _deposit(token, 7 ether);
        source.transition(1, vault, 10_000);
        assertEq(router.totalEffectiveWeight(), 0);
        (uint256 queued,) = router.pendingForfeiture(1, address(token));
        assertEq(queued, 7 ether);
        source.transition(2, BOB, 10_000);
        vm.warp(102);
        router.syncOperator(2);
        router.flushPendingForfeiture(1, address(token));
        assertEq(router.pendingOperatorRewards(2, address(token)), 7 ether);
    }

    function testFourFundedAssetsKeepTheTransitionBoundedWithoutTokenCalls() public {
        _bootstrap();
        for (uint256 i; i < 4; ++i) {
            UnavailableRewardToken token = new UnavailableRewardToken();
            _register(token);
            _deposit(token, 90 ether + 1);
            token.makeUnavailable();
        }
        MockERC20 extra = new MockERC20("Extra", "RWD");
        vm.prank(authority);
        vm.expectRevert(OperatorFeeRouter.RewardAssetLimitReached.selector);
        router.registerRewardAsset(address(extra));

        vm.cool(address(router));
        uint256 gasBefore = gasleft();
        source.transition(1, vault, 10_000);
        uint256 gasUsed = gasBefore - gasleft();
        emit log_named_uint("four funded assets, transition gas", gasUsed);
        assertLt(gasUsed, 1_000_000);
        assertEq(router.totalEffectiveWeight(), 20_000);
    }

    function testRejectsUntrustedCallbackAndStopsAfterConsumerChanges() public {
        _bootstrap();
        MockERC20 token = _newReward();
        vm.expectRevert(abi.encodeWithSelector(OperatorFeeRouter.Unauthorized.selector, address(this)));
        router.onOperatorTransition(1, ALICE, BOB, 10_000, 10_000, 1);
        registry.setConsumer(address(0));
        vm.expectRevert(OperatorFeeRouterV2.GenesisTrackingUnavailable.selector);
        router.syncOperator(1);
        vm.expectRevert(OperatorFeeRouterV2.GenesisTrackingUnavailable.selector);
        router.addRewards(address(token), 1);
        vm.expectRevert(OperatorFeeRouterV2.GenesisTrackingUnavailable.selector);
        router.claimOperatorRewards(1, address(token), ALICE);
    }
}

contract OperatorFeeRouterV2Handler is Test {
    OperatorFeeRouterV2 private immutable _router;
    TransitionSource private immutable _source;
    MockERC20 private immutable _token;
    address[3] private _holders;
    mapping(uint256 id => bool enrolled) public enrolled;
    uint256 public added;
    uint256 public claimed;

    constructor(OperatorFeeRouterV2 router, TransitionSource source, MockERC20 token, address[3] memory holders) {
        _router = router;
        _source = source;
        _token = token;
        _holders = holders;
        for (uint256 id = 1; id <= 3; ++id) {
            enrolled[id] = true;
        }
    }

    function transfer(uint256 rawId, uint256 rawHolder) external {
        uint256 id = bound(rawId, 1, 3);
        uint256 holder = bound(rawHolder, 0, 3);
        address owner = holder == 3 ? _source.collection().vault() : _holders[holder];
        if (owner == _source.collection().ownerOf(id)) return;
        _source.transition(id, owner, 10_000);
        enrolled[id] = false;
    }

    function activateTier(uint256 rawId) external {
        uint256 id = bound(rawId, 1, 3);
        address owner = _source.collection().ownerOf(id);
        uint16 multiplier = _source.registry().multiplierBps(id);
        if (owner == _source.collection().vault() || multiplier != 10_000) return;
        _source.transition(id, owner, 11_000);
    }

    function enroll(uint256 rawId, bool advanceTime) external {
        uint256 id = bound(rawId, 1, 3);
        if (advanceTime) vm.warp(block.timestamp + 1);
        (, uint64 transferredAt) = _source.genesisTransferState(id);
        if (_source.collection().ownerOf(id) != _source.collection().vault() && block.timestamp > transferredAt) {
            enrolled[id] = true;
        }
        _router.syncOperator(id);
    }

    function deposit(uint256 rawAmount) external {
        if (!enrolled[1] && !enrolled[2] && !enrolled[3]) return;
        uint256 amount = bound(rawAmount, 1, 1 ether);
        _token.mint(address(this), amount);
        _token.approve(address(_router), amount);
        _router.addRewards(address(_token), amount);
        added += amount;
    }

    function claim(uint256 rawId) external {
        uint256 id = bound(rawId, 1, 3);
        if (_router.pendingOperatorRewards(id, address(_token)) == 0) return;
        address owner = _source.collection().ownerOf(id);
        vm.prank(owner);
        claimed += _router.claimOperatorRewards(id, address(_token), owner);
    }

    function flush(uint256 rawId) external {
        uint256 id = bound(rawId, 1, 3);
        (uint256 amount, uint256 remainder) = _router.pendingForfeiture(id, address(_token));
        if (amount == 0 && remainder == 0 || _router.totalEffectiveWeight() == _router.effectiveWeight(id)) return;
        _router.flushPendingForfeiture(id, address(_token));
    }
}

contract OperatorFeeRouterV2InvariantTest is OperatorFeeRouterV2Fixture {
    OperatorFeeRouterV2Handler private handler;
    MockERC20 private token;

    function setUp() public override {
        super.setUp();
        _bootstrap();
        token = _newReward();
        handler = new OperatorFeeRouterV2Handler(router, source, token, [ALICE, BOB, CAROL]);
        targetContract(address(handler));
    }

    function invariant_ExactWeightAndRewardConservation() public view {
        (uint256 index, uint256 carry,,, uint256 liability,,,,) = router.rewardBook(address(token));
        uint256 scaled = carry;
        uint256 expectedTotal;
        uint256 ray = router.RAY();
        for (uint256 id = 1; id <= 3; ++id) {
            uint256 expectedWeight = handler.enrolled(id) ? registry.multiplierBps(id) : 0;
            expectedTotal += expectedWeight;
            assertEq(router.effectiveWeight(id), expectedWeight);
            (uint256 checkpoint, uint256 remainder, uint256 accrued) = router.operatorAssetState(id, address(token));
            (uint256 queued, uint256 queuedRemainder) = router.pendingForfeiture(id, address(token));
            scaled += (accrued + queued) * ray + remainder + queuedRemainder + expectedWeight * (index - checkpoint);
        }
        assertEq(router.totalEffectiveWeight(), expectedTotal);
        assertEq(scaled, liability * ray);
        assertEq(liability, handler.added() - handler.claimed());
        assertEq(token.balanceOf(address(router)), liability);
    }
}
