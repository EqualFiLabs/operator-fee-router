// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IOperatorCollection} from "../../interfaces/IOperatorCollection.sol";
import {IActivationRegistryReader} from "../interfaces/IActivationRegistryReader.sol";
import {IRouterErrors} from "../interfaces/IRouterErrors.sol";
import {IRouterEvents} from "../interfaces/IRouterEvents.sol";
import {IStaticsTransferSource} from "../interfaces/IStaticsTransferSource.sol";
import {
    OperatorAssetState,
    Registration,
    RegistrationStatus,
    RewardBook,
    RouterConstants
} from "../shared/RouterTypes.sol";
import {LibRewards} from "./LibRewards.sol";
import {LibRouterStorage} from "./LibRouterStorage.sol";

/// @notice Lazy registration validity against live Statics state, and registration transitions.
library LibRegistration {
    /// @dev A Statics transfer-view read costs about 10k gas. The cap turns a gas-exhausting view into an unavailable
    /// one, so claims fall back to the owner and multiplier checks instead of failing. Starving the read below its
    /// real cost would leave the caller too little gas to finish (EIP-150), so the cap cannot be used to skip it.
    uint256 internal constant STATICS_VIEW_GAS = 100_000;

    // ---------------------------------------------------------------------
    // Live reads
    // ---------------------------------------------------------------------

    /// @notice Reads the Statics transfer record. Returns `ok == false` on revert or malformed data.
    function readTransferState(LibRouterStorage.Layout storage l, uint256 operatorId)
        internal
        view
        returns (bool ok, uint64 nonce, uint64 lastTransferAt)
    {
        (bool success, uint256 rawNonce, uint256 rawLastTransferAt) = _staticsRead(
            l.staticsDiamond, abi.encodeCall(IStaticsTransferSource.genesisTransferState, (operatorId)), 64
        );
        if (!success || rawNonce > type(uint64).max || rawLastTransferAt > type(uint64).max) return (false, 0, 0);
        return (true, uint64(rawNonce), uint64(rawLastTransferAt));
    }

    /// @notice Reads Tracking Start. Returns `ok == false` on revert or malformed data.
    function readTrackingStart(LibRouterStorage.Layout storage l) internal view returns (bool ok, uint64 startedAt) {
        (bool success, uint256 raw,) = _staticsRead(
            l.staticsDiamond, abi.encodeCall(IStaticsTransferSource.genesisTransferTrackingStartedAt, ()), 32
        );
        if (!success || raw > type(uint64).max) return (false, 0);
        return (true, uint64(raw));
    }

    /// @dev Calls a Statics view under the gas cap and copies at most two words of its response into scratch space.
    /// The response's size is checked without copying it, so an oversized response costs the caller nothing beyond
    /// the cap. `ok` requires a successful call returning exactly `expectedSize` bytes; `second` is meaningful only
    /// when `expectedSize` is 64.
    function _staticsRead(address target, bytes memory callData, uint256 expectedSize)
        private
        view
        returns (bool ok, uint256 first, uint256 second)
    {
        uint256 gasCap = STATICS_VIEW_GAS;
        assembly ("memory-safe") {
            let success := staticcall(gasCap, target, add(callData, 0x20), mload(callData), 0x00, 0x40)
            ok := and(success, eq(returndatasize(), expectedSize))
            first := mload(0x00)
            second := mload(0x20)
        }
    }

    /// @notice True while tracking has started and the Statics Diamond is the registry's active consumer.
    function trackingActive(LibRouterStorage.Layout storage l) internal view returns (bool active, uint64 startedAt) {
        bool ok;
        (ok, startedAt) = readTrackingStart(l);
        if (!ok || startedAt == 0) return (false, 0);
        active = IActivationRegistryReader(l.activationRegistry).activeConsumer() == l.staticsDiamond;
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

    /// @notice Validity of `registration` against live owner, nonce (when readable) and multiplier.
    function status(LibRouterStorage.Layout storage l, uint256 operatorId, Registration memory registration)
        internal
        view
        returns (RegistrationStatus result, uint16 liveMultiplierBps)
    {
        if (registration.weight == 0) return (RegistrationStatus.None, 0);
        if (readOwner(l, operatorId) != registration.owner) return (RegistrationStatus.Stale, 0);
        (bool ok, uint64 nonce,) = readTransferState(l, operatorId);
        if (ok && nonce != registration.nonce) return (RegistrationStatus.Stale, 0);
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
