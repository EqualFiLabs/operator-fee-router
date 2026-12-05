// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRouterErrors} from "../../src/diamond/interfaces/IRouterErrors.sol";
import {IRouterEvents} from "../../src/diamond/interfaces/IRouterEvents.sol";
import {RewardBook} from "../../src/diamond/shared/RouterTypes.sol";
import {MockERC20} from "../mocks/MockTokens.sol";
import {RouterFixture} from "./Fixture.sol";
import {MockDecimalsToken} from "./mocks/MockRouterTokens.sol";

contract PlainAuthority {}

contract RewardAssetsTest is RouterFixture {
    function test_AuthorityAndProposersManageAssets() public {
        MockERC20 token = new MockERC20("A", "A");
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, outsider));
        vm.prank(outsider);
        router.registerRewardAsset(address(token));

        authority.grant(_proposerRole(), alice);
        vm.expectEmit(address(router));
        emit IRouterEvents.RewardAssetRegistered(address(token));
        vm.prank(alice);
        router.registerRewardAsset(address(token));
        assertTrue(router.isRewardAsset(address(token)));
        assertTrue(router.rewardAssetEnabled(address(token)));

        vm.prank(alice);
        router.setRewardAssetEnabled(address(token), false);
        assertFalse(router.rewardAssetEnabled(address(token)));

        // Proposers cannot deregister or recover; those stay with the authority.
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, alice));
        vm.prank(alice);
        router.deregisterRewardAsset(address(token));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, alice));
        vm.prank(alice);
        router.recoverSurplus(address(token), alice, 1);
    }

    function test_AssetManagerLookupFailsClosedForPlainAuthority() public {
        PlainAuthority plain = new PlainAuthority();
        vm.prank(address(authority));
        router.nominateAuthority(address(plain));
        vm.prank(address(plain));
        router.acceptAuthority();

        MockERC20 token = new MockERC20("A", "A");
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.Unauthorized.selector, alice));
        vm.prank(alice);
        router.registerRewardAsset(address(token));
        vm.prank(address(plain));
        router.registerRewardAsset(address(token));
        assertTrue(router.isRewardAsset(address(token)));
    }

    function test_RegistrationValidation() public {
        vm.startPrank(address(authority));
        vm.expectRevert(IRouterErrors.ZeroAddress.selector);
        router.registerRewardAsset(address(0));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.AddressHasNoCode.selector, outsider));
        router.registerRewardAsset(outsider);

        MockDecimalsToken wide = new MockDecimalsToken(19);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.UnsupportedRewardAssetDecimals.selector, wide, 19));
        router.registerRewardAsset(address(wide));
        router.registerRewardAsset(address(new MockDecimalsToken(18)));
        router.registerRewardAsset(address(new MockDecimalsToken(0)));

        // A contract without decimals() cannot be registered.
        vm.expectRevert();
        router.registerRewardAsset(address(registry));

        MockERC20 token = new MockERC20("A", "A");
        router.registerRewardAsset(address(token));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.RewardAssetAlreadyRegistered.selector, token));
        router.registerRewardAsset(address(token));
        vm.stopPrank();
    }

    function test_CapOfSixtyFourWithSlotReuse() public {
        address[] memory tokens = new address[](64);
        vm.startPrank(address(authority));
        for (uint256 i; i < 64; ++i) {
            tokens[i] = address(new MockERC20("A", "A"));
            router.registerRewardAsset(tokens[i]);
        }
        assertEq(router.rewardAssetCount(), 64);
        address extra = address(new MockERC20("B", "B"));
        vm.expectRevert(IRouterErrors.RewardAssetLimitReached.selector);
        router.registerRewardAsset(extra);

        router.setRewardAssetEnabled(tokens[10], false);
        router.deregisterRewardAsset(tokens[10]);
        assertEq(router.rewardAssetCount(), 63);
        assertEq(router.rewardAssetAt(10), tokens[63]);
        router.registerRewardAsset(extra);
        assertEq(router.rewardAssetCount(), 64);

        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.RewardAssetPermanentlyDeregistered.selector, tokens[10]));
        router.registerRewardAsset(tokens[10]);
        vm.stopPrank();
    }

    function test_DisableKeepsClaimsAndDeregistrationExpiresLiability() public {
        MockERC20 token = _newToken();
        _giveAndRegister(1, alice);
        _deposit(token, 90 ether);

        vm.prank(address(authority));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.RewardAssetNotClaimOnly.selector, token));
        router.deregisterRewardAsset(address(token));

        vm.prank(address(authority));
        router.setRewardAssetEnabled(address(token), false);
        token.mint(contributor, 1);
        vm.prank(contributor);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.RewardAssetDisabled.selector, token));
        router.addRewards(address(token), 1);

        assertEq(_claim(1, token, alice), 90 ether);
        assertEq(router.rewardBook(address(token)).liability, 0);

        vm.expectEmit(address(router));
        emit IRouterEvents.RewardAssetDeregistered(address(token), 0);
        vm.prank(address(authority));
        router.deregisterRewardAsset(address(token));
        assertTrue(router.isRewardAssetDeregistered(address(token)));
        assertFalse(router.isRewardAsset(address(token)));
        assertEq(router.rewardAssetCount(), 0);

        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.RewardAssetNotRegistered.selector, token));
        router.pendingOperatorRewards(1, address(token));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.RewardAssetNotRegistered.selector, token));
        vm.prank(address(authority));
        router.setRewardAssetEnabled(address(token), true);
    }

    function test_DeregistrationExpiresOutstandingAndHeldValue() public {
        MockERC20 token = _newToken();
        _giveAndRegister(1, alice);
        _deposit(token, 30 ether);
        collection.transfer(1, bob);
        router.syncOperator(1); // weight now zero: alice's 30 is held
        (uint256 held,) = router.heldForfeiture(address(token));
        assertEq(held, 30 ether);

        vm.startPrank(address(authority));
        router.setRewardAssetEnabled(address(token), false);
        router.deregisterRewardAsset(address(token));
        vm.stopPrank();

        RewardBook memory book = router.rewardBook(address(token));
        assertEq(router.expiredRewards(address(token)), 30 ether);
        assertEq(book.liability, 0);
        assertEq(book.heldForfeiture, 0);
        assertEq(book.totalAdded, book.totalClaimed + router.expiredRewards(address(token)));
        assertEq(router.availableSurplus(address(token)), 30 ether);

        vm.prank(address(authority));
        router.recoverSurplus(address(token), carol, 30 ether);
        assertEq(token.balanceOf(carol), 30 ether);
    }

    function test_RecoverSurplusOnlyAboveLiability() public {
        MockERC20 token = _newToken();
        _giveAndRegister(1, alice);
        _deposit(token, 10 ether);
        token.mint(address(router), 4 ether);
        assertEq(router.availableSurplus(address(token)), 4 ether);

        vm.startPrank(address(authority));
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InsufficientSurplus.selector, token, 5 ether, 4 ether));
        router.recoverSurplus(address(token), carol, 5 ether);
        vm.expectRevert(IRouterErrors.ZeroAmount.selector);
        router.recoverSurplus(address(token), carol, 0);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidReceiver.selector, address(router)));
        router.recoverSurplus(address(token), address(router), 1);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InvalidReceiver.selector, address(0)));
        router.recoverSurplus(address(token), address(0), 1);
        vm.expectEmit(address(router));
        emit IRouterEvents.SurplusRecovered(address(token), carol, 4 ether);
        router.recoverSurplus(address(token), carol, 4 ether);
        vm.stopPrank();
        assertEq(_claim(1, token, alice), 10 ether);

        MockERC20 stray = new MockERC20("Stray", "S");
        stray.mint(address(router), 7);
        vm.prank(address(authority));
        router.recoverSurplus(address(stray), carol, 7);
        assertEq(stray.balanceOf(carol), 7);
    }
}
