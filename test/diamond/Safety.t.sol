// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRouterErrors} from "../../src/diamond/interfaces/IRouterErrors.sol";
import {MockReentrantToken, MockSenderFeeToken} from "../mocks/MockTokens.sol";
import {RouterFixture} from "./Fixture.sol";
import {MockFalseReturnToken, MockReentrantOutToken} from "./mocks/MockRouterTokens.sol";

contract SafetyTest is RouterFixture {
    function test_InboundCallbackCannotReenterAnyFacet() public {
        MockReentrantToken token = new MockReentrantToken();
        vm.prank(address(authority));
        router.registerRewardAsset(address(token));
        _giveAndRegister(1, alice);

        token.setCallback(address(router), abi.encodeCall(router.syncOperator, (1)));
        token.mint(contributor, 10 ether);
        vm.startPrank(contributor);
        token.approve(address(router), 10 ether);
        router.addRewards(address(token), 10 ether);
        vm.stopPrank();
        assertTrue(token.callbackAttempted());
        assertFalse(token.callbackSucceeded());
    }

    function test_OutboundCallbackSeesSettledStateAndCannotReenter() public {
        MockReentrantOutToken token = new MockReentrantOutToken();
        vm.prank(address(authority));
        router.registerRewardAsset(address(token));
        _giveAndRegister(1, alice);
        token.mint(contributor, 10 ether);
        vm.startPrank(contributor);
        token.approve(address(router), 10 ether);
        router.addRewards(address(token), 10 ether);
        vm.stopPrank();

        token.setCallback(address(router), abi.encodeCall(router.claimOperatorRewards, (1, address(token), alice)));
        vm.prank(alice);
        router.claimOperatorRewards(1, address(token), alice);
        assertTrue(token.attempted());
        assertFalse(token.succeeded());
        assertEq(token.result(), abi.encodeWithSelector(IRouterErrors.Reentrancy.selector));

        // A read during the outbound transfer already sees the claim recorded.
        token.mint(contributor, 10 ether);
        vm.startPrank(contributor);
        token.approve(address(router), 10 ether);
        router.addRewards(address(token), 10 ether);
        vm.stopPrank();
        token.setCallback(address(router), abi.encodeCall(router.rewardBook, (address(token))));
        vm.prank(alice);
        router.claimOperatorRewards(1, address(token), alice);
        assertTrue(token.succeeded());
        (,,,, uint256 liability,,,,,,) = abi.decode(
            token.result(),
            (uint256, uint256, uint256, uint256, uint256, uint256, uint256, uint256, uint256, bool, bool)
        );
        assertEq(liability, 0);
    }

    function test_InexactOutboundTransferReverts() public {
        MockSenderFeeToken token = new MockSenderFeeToken();
        vm.prank(address(authority));
        router.registerRewardAsset(address(token));
        _giveAndRegister(1, alice);
        token.mint(contributor, 100);
        vm.startPrank(contributor);
        token.approve(address(router), 100);
        router.addRewards(address(token), 100);
        vm.stopPrank();
        token.mint(address(router), 1_000);

        token.setFeeEnabled(true);
        vm.expectRevert(abi.encodeWithSelector(IRouterErrors.InexactTokenTransfer.selector, token, 100, 110, 100));
        vm.prank(alice);
        router.claimOperatorRewards(1, address(token), alice);
    }

    function test_FalseReturningTokenReverts() public {
        MockFalseReturnToken token = new MockFalseReturnToken();
        vm.prank(address(authority));
        router.registerRewardAsset(address(token));
        _giveAndRegister(1, alice);
        token.mint(contributor, 100);
        vm.startPrank(contributor);
        token.approve(address(router), 100);
        router.addRewards(address(token), 100);
        vm.stopPrank();

        token.setFailing(true);
        vm.expectRevert();
        vm.prank(alice);
        router.claimOperatorRewards(1, address(token), alice);
        assertEq(router.rewardBook(address(token)).liability, 100, "failed claim leaves liability");
    }
}
