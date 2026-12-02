// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {RegistrationStatus} from "../shared/RouterTypes.sol";
import {IRouterErrors} from "./IRouterErrors.sol";
import {IRouterEvents} from "./IRouterEvents.sol";

/// @notice Read-only Operator, dependency and constant views.
interface IRouterViews is IRouterErrors, IRouterEvents {
    function registrationOf(uint256 operatorId) external view returns (address owner, uint64 nonce, uint16 weight);
    function registrationStatus(uint256 operatorId) external view returns (RegistrationStatus);
    function effectiveWeight(uint256 operatorId) external view returns (uint256);
    function eligibleAt(uint256 operatorId) external view returns (uint64);
    function pendingOperatorRewards(uint256 operatorId, address asset) external view returns (uint256 amount);
    function pendingOperatorRewardsAll(uint256 operatorId)
        external
        view
        returns (address[] memory assets, uint256[] memory amounts);
    function transferTrackingAvailable() external view returns (bool);
    function operatorCollection() external view returns (address);
    function activationRegistry() external view returns (address);
    function operatorVault() external view returns (address);
    function staticsDiamond() external view returns (address);
    function RAY() external view returns (uint256);
    function COLLECTION_SIZE() external view returns (uint256);
    function MAX_REWARD_ASSETS() external view returns (uint256);
    function MAX_REWARD_ASSET_DECIMALS() external view returns (uint8);
    function MAX_OUTSTANDING_REWARD_UNITS() external view returns (uint256);
    function MIN_MULTIPLIER_BPS() external view returns (uint16);
    function MAX_MULTIPLIER_BPS() external view returns (uint16);
    function MIN_MATURITY_DELAY() external view returns (uint64);
    function MAX_MATURITY_DELAY() external view returns (uint64);
    function MAX_OPERATOR_BATCH() external view returns (uint256);
}
