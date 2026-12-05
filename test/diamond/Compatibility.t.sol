// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {MockERC20} from "../mocks/MockTokens.sol";
import {RouterFixture} from "./Fixture.sol";

/// @dev The router surface Bonanza and Rooms call, copied from their integration interfaces.
interface IGameOperatorFeeRouter {
    function addRewards(address asset, uint256 amount) external;
    function isRewardAsset(address asset) external view returns (bool);
    function rewardAssetEnabled(address asset) external view returns (bool);
    function bootstrapFinalized() external view returns (bool);
    function totalEffectiveWeight() external view returns (uint256);
}

/// @dev Mirrors the games' readiness check and exact contribution.
contract GameContributor {
    error RouterNotReady();

    IGameOperatorFeeRouter internal immutable router;

    constructor(address router_) {
        router = IGameOperatorFeeRouter(router_);
    }

    function ready(address asset) public view returns (bool) {
        return router.bootstrapFinalized() && router.totalEffectiveWeight() != 0 && router.isRewardAsset(asset)
            && router.rewardAssetEnabled(asset);
    }

    function contribute(MockERC20 asset, uint256 amount) external {
        if (!ready(address(asset))) revert RouterNotReady();
        asset.approve(address(router), amount);
        router.addRewards(address(asset), amount);
    }
}

contract CompatibilityTest is RouterFixture {
    function test_GamesSeeRouterNotReadyUntilAnOperatorRegisters() public {
        MockERC20 token = _newToken();
        GameContributor game = new GameContributor(address(router));
        token.mint(address(game), 10 ether);
        assertFalse(game.ready(address(token)));
        vm.expectRevert(GameContributor.RouterNotReady.selector);
        game.contribute(token, 10 ether);

        _giveAndRegister(1, alice);
        assertTrue(game.ready(address(token)));
        game.contribute(token, 10 ether);
        assertEq(router.pendingOperatorRewards(1, address(token)), 10 ether);

        vm.prank(address(authority));
        router.setRewardAssetEnabled(address(token), false);
        assertFalse(game.ready(address(token)));
    }

    function test_V1ClaimAndPendingSignatures() public {
        MockERC20 token = _newToken();
        _giveAndRegister(1, alice);
        _deposit(token, 5 ether);
        (bool ok, bytes memory result) = address(router)
            .staticcall(abi.encodeWithSignature("pendingOperatorRewards(uint256,address)", 1, address(token)));
        assertTrue(ok);
        assertEq(abi.decode(result, (uint256)), 5 ether);
        vm.prank(alice);
        (ok, result) = address(router)
            .call(abi.encodeWithSignature("claimOperatorRewards(uint256,address,address)", 1, address(token), alice));
        assertTrue(ok);
        assertEq(abi.decode(result, (uint256)), 5 ether);
    }
}
