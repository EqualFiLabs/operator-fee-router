// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {SyncResult} from "../shared/RouterTypes.sol";
import {IRouterErrors} from "./IRouterErrors.sol";
import {IRouterEvents} from "./IRouterEvents.sol";

/// @notice Operator registration, synchronization and claims.
interface IOperators is IRouterErrors, IRouterEvents {
    function registerOperator(uint256 operatorId) external;
    function registerOperators(uint256[] calldata operatorIds) external;
    function syncOperator(uint256 operatorId) external returns (SyncResult result);
    function syncOperators(uint256[] calldata operatorIds) external returns (SyncResult[] memory results);
    function claimOperatorRewards(uint256 operatorId, address asset, address receiver) external returns (uint256 amount);
    function claimOperatorRewardsBatch(uint256[] calldata operatorIds, address[] calldata assets, address receiver)
        external
        returns (uint256[] memory amounts);
}
