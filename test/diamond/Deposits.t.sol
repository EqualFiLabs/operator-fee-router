// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {OperatorFeeRouter} from "../../src/OperatorFeeRouter.sol";
import {IOperatorFeeRouterDiamond} from "../../src/diamond/interfaces/IOperatorFeeRouterDiamond.sol";
import {IRouterErrors} from "../../src/diamond/interfaces/IRouterErrors.sol";
import {IRouterEvents} from "../../src/diamond/interfaces/IRouterEvents.sol";
import {LibRewards} from "../../src/diamond/libraries/LibRewards.sol";
import {RewardBook} from "../../src/diamond/shared/RouterTypes.sol";
import {
    MockActivationRegistry as V1Registry,
    MockAuthority as V1Authority,
    MockOperatorCollection as V1Collection,
    MockVault as V1Vault
} from "../mocks/MockOperatorSystem.sol";
import {MockERC20, MockFeeToken} from "../mocks/MockTokens.sol";
import {RouterFixture} from "./Fixture.sol";

contract V1SettlementHarness is OperatorFeeRouter {
    constructor(address collection, address registry, address vault, address timelock)
        OperatorFeeRouter(collection, registry, vault, timelock)
    {}

    function settlementDelta(uint16 weight, uint256 indexDeltaRay, uint256 priorRemainderRay)
        external
        pure
        returns (uint256, uint256)
    {
        return _settlementDelta(weight, indexDeltaRay, priorRemainderRay);
    }
}

/// @dev Reads the router's surplus for itself from inside `transferFrom`, after the router has been credited.
contract SurplusProbeToken is MockERC20 {
    address public router;
    uint256 public observedSurplus = type(uint256).max;

    constructor() MockERC20("Probe", "PRB") {}

    function setRouter(address router_) external {
        router = router_;
    }

    function transferFrom(address from, address to, uint256 value) public override returns (bool) {
        bool result = super.transferFrom(from, to, value);
        if (router != address(0)) observedSurplus = IOperatorFeeRouterDiamond(router).availableSurplus(address(this));
        return result;
    }
}

contract DepositsTest is RouterFixture {
    MockERC20 internal token;

    function setUp() public override {
        super.setUp();
        token = _newToken();
    }

    function test_TokenCallbackNeverSeesTheDepositAsSurplus() public {
        SurplusProbeToken probe = new SurplusProbeToken();
        vm.prank(address(authority));
        router.registerRewardAsset(address(probe));
        _giveAndRegister(1, alice);
        probe.setRouter(address(router));
        probe.mint(contributor, 50 ether);
        vm.startPrank(contributor);
        probe.approve(address(router), 50 ether);
        router.addRewards(address(probe), 50 ether);
        vm.stopPrank();
        assertEq(probe.observedSurplus(), 0);
        assertEq(router.rewardBook(address(probe)).liability, 50 ether);
    }

    function test_FailedPullLeavesNoAccounting() public {
        _giveAndRegister(1, alice);
        token.mint(contributor, 10 ether);
        vm.prank(contributor);
        vm.expectRevert();
        router.addRewards(address(token), 10 ether);
        RewardBook memory book = router.rewardBook(address(token));
        assertEq(book.liability, 0);
        assertEq(book.totalAdded, 0);
        assertEq(book.indexRay, 0);
    }

    function test_RevertsWithoutRegisteredWeight() public {
        token.mint(contributor, 1 ether);
        vm.startPrank(contributor);
        token.approve(address(router), 1 ether);
        vm.expectRevert(IRouterErrors.ZeroEffectiveWeight.selector);
        router.addRewards(address(token), 1 ether);
        vm.stopPrank();
    }

    function test_RejectsInvalidDeposits() public {
        _giveAndRegister(1, alice);
        vm.startPrank(contributor);
        vm.expectRevert(IRouterErrors.ZeroAmount.selector);
        router.addRewards(address(token), 0);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.RewardAssetNotRegistered.selector, outsider));
        router.addRewards(outsider, 1);
        vm.stopPrank();

        MockFeeToken fee = new MockFeeToken();
        vm.prank(address(authority));
        router.registerRewardAsset(address(fee));
        fee.setFeeEnabled(true);
        fee.mint(contributor, 100);
        vm.startPrank(contributor);
        fee.approve(address(router), 100);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InexactTokenTransfer.selector, fee, 100, 100, 90));
        router.addRewards(address(fee), 100);
        vm.stopPrank();
    }

    function test_LiabilityCap() public {
        _giveAndRegister(1, alice);
        uint256 cap = type(uint96).max;
        _deposit(token, cap);
        token.mint(contributor, 1);
        vm.startPrank(contributor);
        token.approve(address(router), 1);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.RewardLiabilityLimitExceeded.selector, token, cap, 1, cap));
        router.addRewards(address(token), 1);
        vm.stopPrank();
        assertEq(_claim(1, token, alice), cap);
        _deposit(token, 1);
    }

    function test_IndexesAcrossWeightWithExactRemainder() public {
        _giveAndRegister(1, alice);
        _give(2, bob);
        registry.activate(2, 1);
        _mature();
        _register(2, bob);
        assertEq(router.totalEffectiveWeight(), 20_500);

        _fund(token, 1_000);
        vm.expectEmit(address(router));
        emit IRouterEvents.RewardsAdded(contributor, address(token), 1_000, 20_500, (1_000 * RAY) / 20_500);
        vm.prank(contributor);
        router.addRewards(address(token), 1_000);
        RewardBook memory book = router.rewardBook(address(token));
        assertEq(book.indexRay, (1_000 * RAY) / 20_500);
        assertEq(book.indexRemainder, (1_000 * RAY) % 20_500);
        assertEq(book.totalAdded, 1_000);
        assertEq(book.liability, 1_000);

        uint256 alicePending = router.pendingOperatorRewards(1, address(token));
        uint256 bobPending = router.pendingOperatorRewards(2, address(token));
        assertLe(alicePending + bobPending, 1_000);
        assertEq(alicePending, 487); // 1000 * 10000 / 20500 = 487.8
        assertEq(bobPending, 512); // 1000 * 10500 / 20500 = 512.1
    }

    function test_DepositDoesNotTouchRegistrations() public {
        _giveAndRegister(1, alice);
        _giveAndRegister(2, bob);
        collection.transfer(1, carol); // stale, unprocessed
        (address owner, uint64 nonce, uint16 weight) = router.registrationOf(1);
        _deposit(token, 100 ether);
        (address ownerAfter, uint64 nonceAfter, uint16 weightAfter) = router.registrationOf(1);
        assertEq(ownerAfter, owner);
        assertEq(nonceAfter, nonce);
        assertEq(weightAfter, weight);
        assertEq(router.totalEffectiveWeight(), 20_000, "stale weight still counted");
    }

    function test_HeldForfeitureIsReleasedByNextIndexIncrease() public {
        _giveAndRegister(1, alice);
        _deposit(token, 40 ether);
        collection.transfer(1, bob);
        router.syncOperator(1);
        (uint256 held, uint256 heldRemainder) = router.heldForfeiture(address(token));
        assertEq(held, 40 ether);
        assertEq(heldRemainder, 0);
        assertEq(router.rewardBook(address(token)).liability, 40 ether, "forfeiture keeps liability");

        vm.expectRevert(IRouterErrors.ZeroEffectiveWeight.selector);
        router.redistributeHeldForfeiture(address(token));

        _mature();
        _register(1, bob);
        _giveAndRegister(2, carol);
        _fund(token, 10 ether);
        vm.expectEmit(address(router));
        emit IRouterEvents.HeldForfeitureReleased(address(token), 40 ether, 0, 20_000);
        vm.prank(contributor);
        router.addRewards(address(token), 10 ether);
        (held,) = router.heldForfeiture(address(token));
        assertEq(held, 0);
        assertEq(router.pendingOperatorRewards(1, address(token)), 25 ether);
        assertEq(router.pendingOperatorRewards(2, address(token)), 25 ether);
    }

    function test_AnyoneCanRedistributeHeldForfeitureOfClaimOnlyAsset() public {
        _giveAndRegister(1, alice);
        _deposit(token, 40 ether);
        collection.transfer(1, bob);
        router.syncOperator(1);
        vm.prank(address(authority));
        router.setRewardAssetEnabled(address(token), false);
        _giveAndRegister(2, carol);

        vm.prank(outsider);
        (uint256 amount, uint256 remainderRay) = router.redistributeHeldForfeiture(address(token));
        assertEq(amount, 40 ether);
        assertEq(remainderRay, 0);
        assertEq(router.pendingOperatorRewards(2, address(token)), 40 ether);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.NoHeldForfeiture.selector, token));
        router.redistributeHeldForfeiture(address(token));
    }

    function testFuzz_SettlementDeltaMatchesV1(uint16 weight, uint256 indexDeltaRay, uint256 priorRemainderRay) public {
        weight = uint16(bound(weight, 10_000, 12_500));
        indexDeltaRay = bound(indexDeltaRay, 0, type(uint96).max * RAY / 10_000);
        priorRemainderRay = bound(priorRemainderRay, 0, RAY - 1);
        V1Vault v1Vault = new V1Vault();
        V1Collection v1Collection = new V1Collection(address(v1Vault));
        V1Registry v1Registry = new V1Registry(address(v1Collection));
        v1Collection.bindActivationRegistry(address(v1Registry));
        V1SettlementHarness v1 = new V1SettlementHarness(
            address(v1Collection), address(v1Registry), address(v1Vault), address(new V1Authority())
        );

        (uint256 expectedAccrued, uint256 expectedRemainder) =
            v1.settlementDelta(weight, indexDeltaRay, priorRemainderRay);
        (uint256 accrued, uint256 remainder) = LibRewards.settlementDelta(weight, indexDeltaRay, priorRemainderRay);
        assertEq(accrued, expectedAccrued);
        assertEq(remainder, expectedRemainder);
    }

    function testFuzz_DepositsNeverOverCredit(uint96[4] memory amounts, uint8 tier) public {
        _giveAndRegister(1, alice);
        _give(2, bob);
        registry.activate(2, uint8(bound(tier, 1, 5)));
        _mature();
        _register(2, bob);
        uint256 total;
        for (uint256 i; i < amounts.length; ++i) {
            uint256 amount = bound(amounts[i], 1, type(uint96).max / 8);
            total += amount;
            _deposit(token, amount);
        }
        uint256 owed =
            router.pendingOperatorRewards(1, address(token)) + router.pendingOperatorRewards(2, address(token));
        assertLe(owed, total);
        assertLe(total - owed, amounts.length + 1, "rounding dust stays within one unit per deposit");
        assertEq(router.rewardBook(address(token)).liability, total);
    }
}
