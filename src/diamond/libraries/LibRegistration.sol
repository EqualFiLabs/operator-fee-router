// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IOperatorCollection} from "../../interfaces/IOperatorCollection.sol";
import {IActivationRegistryReader} from "../interfaces/IActivationRegistryReader.sol";
import {IRouterErrors} from "../interfaces/IRouterErrors.sol";
import {IRouterEvents} from "../interfaces/IRouterEvents.sol";
import {
    OperatorAssetState,
    Registration,
    RegistrationStatus,
    RewardBook,
    RouterConstants,
    TransferState
} from "../shared/RouterTypes.sol";
import {LibRewards} from "./LibRewards.sol";
import {LibRouterStorage} from "./LibRouterStorage.sol";

/// @notice Lazy registration validity against the router's own transfer record, and registration transitions.
library LibRegistration {
    // ---------------------------------------------------------------------
    // Reads
    // ---------------------------------------------------------------------

    /// @notice The transfer record written by `onGenesisTransition`.
    function transferState(LibRouterStorage.Layout storage l, uint256 operatorId)
        internal
        view
        returns (uint64 nonce, uint64 lastTransferAt)
    {
        TransferState storage record = l.transfers[operatorId];
        return (record.nonce, record.lastTransferAt);
    }

    /// @notice True while tracking has started and the router is still the registry's active consumer. If the
    /// consumer moves elsewhere the nonces stop, so new registrations stop with them.
    function trackingActive(LibRouterStorage.Layout storage l) internal view returns (bool active, uint64 startedAt) {
        startedAt = l.trackingStartedAt;
        if (startedAt == 0) return (false, 0);
        active = IActivationRegistryReader(l.activationRegistry).activeConsumer() == address(this);
    }

    function readOwner(LibRouterStorage.Layout storage l, uint256 operatorId) internal view returns (address) {
        return IOperatorCollection(l.operatorCollection).ownerOf(operatorId);
    }

    function readMultiplier(LibRouterStorage.Layout storage l, uint256 operatorId)
        internal
        view
        returns (uint16 multiplierBps)
    {
        multiplierBps = IActivationRegistryReader(l.activationRegistry).multiplierBps(operatorId);
        if (multiplierBps < RouterConstants.MIN_MULTIPLIER_BPS || multiplierBps > RouterConstants.MAX_MULTIPLIER_BPS) {
            revert IRouterErrors.InvalidMultiplier(operatorId, multiplierBps);
        }
    }

    /// @notice Earliest registration time: maturity after the later of Tracking Start and the last transfer.
    function eligibleAt(LibRouterStorage.Layout storage l, uint64 trackingStartedAt, uint64 lastTransferAt)
        internal
        view
        returns (uint64)
    {
        uint64 base = lastTransferAt > trackingStartedAt ? lastTransferAt : trackingStartedAt;
        return base + l.maturityDelay;
    }

    /// @notice Validity of `registration` against live owner, recorded nonce and live multiplier.
    function status(LibRouterStorage.Layout storage l, uint256 operatorId, Registration memory registration)
        internal
        view
        returns (RegistrationStatus result, uint16 liveMultiplierBps)
    {
        if (registration.weight == 0) return (RegistrationStatus.None, 0);
        if (readOwner(l, operatorId) != registration.owner) return (RegistrationStatus.Stale, 0);
        if (l.transfers[operatorId].nonce != registration.nonce) return (RegistrationStatus.Stale, 0);
        liveMultiplierBps = readMultiplier(l, operatorId);
        if (liveMultiplierBps < registration.weight) return (RegistrationStatus.Stale, liveMultiplierBps);
        return (RegistrationStatus.Valid, liveMultiplierBps);
    }

    // ---------------------------------------------------------------------
    // Transitions
    // ---------------------------------------------------------------------

    /// @notice Creates a registration and starts it at every current Reward Index.
    function register(LibRouterStorage.Layout storage l, uint256 operatorId, address owner, uint64 nonce, uint16 weight)
        internal
    {
        l.registrations[operatorId] = Registration(owner, nonce, weight);
        uint256 totalWeight = l.totalWeight + weight;
        l.totalWeight = totalWeight;

        address[] storage assets = l.rewardAssets;
        uint256 assetCount = assets.length;
        for (uint256 i; i < assetCount; ++i) {
            address asset = assets[i];
            // Accrued and remainder are already zero: never set, or cleared by an earlier forfeiture.
            l.operatorAssets[operatorId][asset].checkpointRay = l.books[asset].indexRay;
        }
        emit IRouterEvents.OperatorRegistered(operatorId, owner, nonce, weight, totalWeight);
    }

    /// @notice Raises a valid registration's Weight after settling every asset at the old Weight.
    function upgrade(LibRouterStorage.Layout storage l, uint256 operatorId, uint16 newWeight) internal {
        Registration storage registration = l.registrations[operatorId];
        uint16 previousWeight = registration.weight;
        LibRewards.settleAll(l, operatorId, previousWeight);
        uint256 totalWeight = l.totalWeight - previousWeight + newWeight;
        l.totalWeight = totalWeight;
        registration.weight = newWeight;
        emit IRouterEvents.OperatorWeightChanged(operatorId, previousWeight, newWeight, totalWeight);
    }

    /// @notice Settles a stale registration, forfeits everything it accrued and deletes it.
    /// @dev Weight is removed before redistribution and checkpoints move after it, so the Operator never shares in
    /// its own forfeiture.
    function forfeit(LibRouterStorage.Layout storage l, uint256 operatorId, Registration memory registration) internal {
        l.totalWeight -= registration.weight;

        address[] storage assets = l.rewardAssets;
        uint256 assetCount = assets.length;
        for (uint256 i; i < assetCount; ++i) {
            _forfeitAsset(l, operatorId, assets[i], registration.weight);
        }

        delete l.registrations[operatorId];
        emit IRouterEvents.OperatorRegistrationForfeited(
            operatorId, registration.owner, registration.nonce, registration.weight, l.totalWeight
        );
    }

    /// @dev Settles in memory: the whole entitlement is forfeited, so only zeros and the new checkpoint are written.
    function _forfeitAsset(LibRouterStorage.Layout storage l, uint256 operatorId, address asset, uint256 weight)
        private
    {
        RewardBook storage book = l.books[asset];
        OperatorAssetState storage state = l.operatorAssets[operatorId][asset];
        uint256 amount = state.accrued;
        uint256 remainderRay = state.settlementRemainderRay;
        bool storedNonzero = amount != 0 || remainderRay != 0;
        uint256 checkpointRay = state.checkpointRay;
        uint256 indexRay = book.indexRay;
        if (indexRay != checkpointRay) {
            uint256 newlyAccrued;
            (newlyAccrued, remainderRay) = LibRewards.settlementDelta(weight, indexRay - checkpointRay, remainderRay);
            amount += newlyAccrued;
        }

        if (amount != 0 || remainderRay != 0) {
            if (storedNonzero) {
                state.accrued = 0;
                state.settlementRemainderRay = 0;
            }
            emit IRouterEvents.OperatorRewardsForfeited(operatorId, asset, amount, remainderRay);
            if (LibRewards.distribute(l, asset, book, amount, remainderRay)) {
                emit IRouterEvents.ForfeitureRedistributed(asset, amount, remainderRay, l.totalWeight, book.indexRay);
            }
            indexRay = book.indexRay;
        }
        if (indexRay != checkpointRay) state.checkpointRay = indexRay;
    }
}
