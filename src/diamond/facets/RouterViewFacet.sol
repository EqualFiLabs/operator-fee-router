// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRouterViews} from "../interfaces/IRouterViews.sol";
import {LibRegistration} from "../libraries/LibRegistration.sol";
import {LibRewards} from "../libraries/LibRewards.sol";
import {LibRouterStorage} from "../libraries/LibRouterStorage.sol";
import {
    OperatorAssetState,
    Registration,
    RegistrationStatus,
    RewardBook,
    RouterConstants
} from "../shared/RouterTypes.sol";

/// @notice Read-only views for interfaces, keepers and indexers.
contract RouterViewFacet is IRouterViews {
    function registrationOf(uint256 operatorId) external view returns (address owner, uint64 nonce, uint16 weight) {
        Registration storage registration = LibRouterStorage.layout().registrations[operatorId];
        return (registration.owner, registration.nonce, registration.weight);
    }

    function registrationStatus(uint256 operatorId) external view returns (RegistrationStatus result) {
        LibRouterStorage.Layout storage l = LibRouterStorage.layout();
        (result,) = LibRegistration.status(l, operatorId, l.registrations[operatorId]);
    }

    function effectiveWeight(uint256 operatorId) external view returns (uint256) {
        return LibRouterStorage.layout().registrations[operatorId].weight;
    }

    /// @notice Earliest time the Operator's current owner can register it; zero while tracking is unavailable.
    function eligibleAt(uint256 operatorId) external view returns (uint64) {
        LibRouterStorage.Layout storage l = LibRouterStorage.layout();
        (bool ok, uint64 trackingStartedAt) = LibRegistration.readTrackingStart(l);
        if (!ok || trackingStartedAt == 0) return 0;
        uint64 lastTransferAt;
        (ok,, lastTransferAt) = LibRegistration.readTransferState(l, operatorId);
        if (!ok) return 0;
        return LibRegistration.eligibleAt(l, trackingStartedAt, lastTransferAt);
    }

    /// @notice Claimable amount at the stored Weight; zero unless the registration is valid.
    function pendingOperatorRewards(uint256 operatorId, address asset) external view returns (uint256) {
        LibRouterStorage.Layout storage l = LibRouterStorage.layout();
        RewardBook storage book = LibRewards.registeredBook(l, asset);
        Registration memory registration = l.registrations[operatorId];
        (RegistrationStatus current,) = LibRegistration.status(l, operatorId, registration);
        if (current != RegistrationStatus.Valid) return 0;
        return _pending(l, operatorId, asset, book, registration.weight);
    }

    function pendingOperatorRewardsAll(uint256 operatorId)
        external
        view
        returns (address[] memory assets, uint256[] memory amounts)
    {
        LibRouterStorage.Layout storage l = LibRouterStorage.layout();
        assets = l.rewardAssets;
        amounts = new uint256[](assets.length);
        Registration memory registration = l.registrations[operatorId];
        (RegistrationStatus current,) = LibRegistration.status(l, operatorId, registration);
        if (current != RegistrationStatus.Valid) return (assets, amounts);
        for (uint256 i; i < assets.length; ++i) {
            amounts[i] = _pending(l, operatorId, assets[i], l.books[assets[i]], registration.weight);
        }
    }

    /// @notice True while new registrations are possible: tracking has started, the Statics Diamond is the
    /// registry's active consumer, and its transfer view answers.
    function transferTrackingAvailable() external view returns (bool) {
        LibRouterStorage.Layout storage l = LibRouterStorage.layout();
        (bool active,) = LibRegistration.trackingActive(l);
        if (!active) return false;
        (bool ok,,) = LibRegistration.readTransferState(l, 1);
        return ok;
    }

    function operatorCollection() external view returns (address) {
        return LibRouterStorage.layout().operatorCollection;
    }

    function activationRegistry() external view returns (address) {
        return LibRouterStorage.layout().activationRegistry;
    }

    function operatorVault() external view returns (address) {
        return LibRouterStorage.layout().operatorVault;
    }

    function staticsDiamond() external view returns (address) {
        return LibRouterStorage.layout().staticsDiamond;
    }

    function RAY() external pure returns (uint256) {
        return RouterConstants.RAY;
    }

    function COLLECTION_SIZE() external pure returns (uint256) {
        return RouterConstants.COLLECTION_SIZE;
    }

    function MAX_REWARD_ASSETS() external pure returns (uint256) {
        return RouterConstants.MAX_REWARD_ASSETS;
    }

    function MAX_REWARD_ASSET_DECIMALS() external pure returns (uint8) {
        return RouterConstants.MAX_REWARD_ASSET_DECIMALS;
    }

    function MAX_OUTSTANDING_REWARD_UNITS() external pure returns (uint256) {
        return RouterConstants.MAX_OUTSTANDING_REWARD_UNITS;
    }

    function MIN_MULTIPLIER_BPS() external pure returns (uint16) {
        return RouterConstants.MIN_MULTIPLIER_BPS;
    }

    function MAX_MULTIPLIER_BPS() external pure returns (uint16) {
        return RouterConstants.MAX_MULTIPLIER_BPS;
    }

    function MIN_MATURITY_DELAY() external pure returns (uint64) {
        return RouterConstants.MIN_MATURITY_DELAY;
    }

    function MAX_MATURITY_DELAY() external pure returns (uint64) {
        return RouterConstants.MAX_MATURITY_DELAY;
    }

    function MAX_OPERATOR_BATCH() external pure returns (uint256) {
        return RouterConstants.MAX_OPERATOR_BATCH;
    }

    function _pending(
        LibRouterStorage.Layout storage l,
        uint256 operatorId,
        address asset,
        RewardBook storage book,
        uint256 weight
    ) private view returns (uint256 amount) {
        OperatorAssetState storage state = l.operatorAssets[operatorId][asset];
        amount = state.accrued;
        uint256 indexDeltaRay = book.indexRay - state.checkpointRay;
        if (indexDeltaRay == 0) return amount;
        (uint256 newlyAccrued,) = LibRewards.settlementDelta(weight, indexDeltaRay, state.settlementRemainderRay);
        amount += newlyAccrued;
    }
}
