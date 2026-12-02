// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRouterErrors} from "./IRouterErrors.sol";
import {IRouterEvents} from "./IRouterEvents.sol";

/// @notice Contributor surface. Signatures match the V1 router used by Bonanza and Rooms.
interface IRewardDeposits is IRouterErrors, IRouterEvents {
    function addRewards(address asset, uint256 amount) external;
    function redistributeHeldForfeiture(address asset) external returns (uint256 amount, uint256 remainderRay);
    function bootstrapFinalized() external view returns (bool);
    function totalEffectiveWeight() external view returns (uint256);
}
