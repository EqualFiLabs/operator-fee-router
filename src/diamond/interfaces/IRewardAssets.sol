// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {RewardBook} from "../shared/RouterTypes.sol";
import {IRouterErrors} from "./IRouterErrors.sol";
import {IRouterEvents} from "./IRouterEvents.sol";

/// @notice Reward-asset lifecycle and surplus recovery.
interface IRewardAssets is IRouterErrors, IRouterEvents {
    function registerRewardAsset(address asset) external;
    function setRewardAssetEnabled(address asset, bool enabled) external;
    function deregisterRewardAsset(address asset) external;
    function recoverSurplus(address asset, address receiver, uint256 amount) external;
    function isRewardAsset(address asset) external view returns (bool);
    function rewardAssetEnabled(address asset) external view returns (bool);
    function isRewardAssetDeregistered(address asset) external view returns (bool);
    function expiredRewards(address asset) external view returns (uint256);
    function rewardAssetCount() external view returns (uint256);
    function rewardAssetAt(uint256 index) external view returns (address);
    function rewardAssets() external view returns (address[] memory);
    function rewardBook(address asset) external view returns (RewardBook memory);
    function heldForfeiture(address asset) external view returns (uint256 amount, uint256 remainderRay);
    function availableSurplus(address asset) external view returns (uint256);
}
