// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IOperators} from "../interfaces/IOperators.sol";
import {LibExactTransfer} from "../libraries/LibExactTransfer.sol";
import {LibGenesisFees} from "../libraries/LibGenesisFees.sol";
import {LibRegistration} from "../libraries/LibRegistration.sol";
import {LibRewards} from "../libraries/LibRewards.sol";
import {LibRouterStorage} from "../libraries/LibRouterStorage.sol";
import {
    OperatorAssetState,
    Registration,
    RegistrationStatus,
    RewardBook,
    RouterConstants,
    SyncResult
} from "../shared/RouterTypes.sol";
import {RouterModifiers} from "./RouterModifiers.sol";

/// @notice Owner registration, permissionless synchronization and claims.
contract OperatorFacet is IOperators, RouterModifiers {
    function registerOperator(uint256 operatorId) external nonReentrant {
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        (uint64 nonce, uint16 weight) = _prepareRegistration(l, operatorId, _requireTracking(l));
        LibGenesisFees.collect(l);
        _register(l, operatorId, nonce, weight);
    }

    /// @notice Registers several Operators. Every stale registration in the batch is forfeited before any new
    /// registration starts, so the batch never shares in the forfeitures it triggers.
    function registerOperators(uint256[] calldata operatorIds) external nonReentrant {
        uint256 count = operatorIds.length;
        _requireBatch(count);
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        uint64 trackingStartedAt = _requireTracking(l);
        uint64[] memory nonces = new uint64[](count);
        uint16[] memory weights = new uint16[](count);
        for (uint256 i; i < count; ++i) {
            (nonces[i], weights[i]) = _prepareRegistration(l, operatorIds[i], trackingStartedAt);
        }
        LibGenesisFees.collect(l);
        for (uint256 i; i < count; ++i) {
            _register(l, operatorIds[i], nonces[i], weights[i]);
        }
    }

    function syncOperator(uint256 operatorId) external nonReentrant returns (SyncResult result) {
        (result,) = _sync(LibRouterStorage.state(), operatorId, false);
    }

    function syncOperators(uint256[] calldata operatorIds) external nonReentrant returns (SyncResult[] memory results) {
        _requireBatch(operatorIds.length);
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        results = new SyncResult[](operatorIds.length);
        bool feesCollected;
        for (uint256 i; i < operatorIds.length; ++i) {
            (results[i], feesCollected) = _sync(l, operatorIds[i], feesCollected);
        }
    }

    /// @notice Claims one asset. A stale registration is forfeited instead, and the call returns zero.
    function claimOperatorRewards(uint256 operatorId, address asset, address receiver)
        external
        nonReentrant
        returns (uint256 amount)
    {
        _validateReceiver(receiver);
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        RewardBook storage book = LibRewards.registeredBook(l, asset);
        (bool claimable,) = _syncOwned(l, operatorId, false);
        if (!claimable) return 0;

        amount = _take(l, operatorId, asset, book, receiver);
        if (amount == 0) revert NoRewards();
        book.totalClaimed += amount;
        book.liability -= amount;
        LibExactTransfer.pushExact(asset, receiver, amount);
    }

    /// @notice Claims several assets for several Operators, with one transfer per asset. Stale entries are forfeited
    /// and skipped; the caller must own every valid entry.
    function claimOperatorRewardsBatch(uint256[] calldata operatorIds, address[] calldata assets, address receiver)
        external
        nonReentrant
        returns (uint256[] memory amounts)
    {
        _validateReceiver(receiver);
        _requireBatch(operatorIds.length);
        uint256 assetCount = assets.length;
        if (assetCount == 0 || assetCount > RouterConstants.MAX_REWARD_ASSETS) revert InvalidBatchSize(assetCount);
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        for (uint256 j; j < assetCount; ++j) {
            LibRewards.registeredBook(l, assets[j]);
        }

        amounts = new uint256[](assetCount);
        bool feesCollected;
        for (uint256 i; i < operatorIds.length; ++i) {
            uint256 operatorId = operatorIds[i];
            bool claimable;
            (claimable, feesCollected) = _syncOwned(l, operatorId, feesCollected);
            if (!claimable) continue;
            for (uint256 j; j < assetCount; ++j) {
                address asset = assets[j];
                amounts[j] += _take(l, operatorId, asset, l.books[asset], receiver);
            }
        }

        for (uint256 j; j < assetCount; ++j) {
            uint256 amount = amounts[j];
            if (amount == 0) continue;
            RewardBook storage book = l.books[assets[j]];
            book.totalClaimed += amount;
            book.liability -= amount;
        }
        for (uint256 j; j < assetCount; ++j) {
            if (amounts[j] != 0) LibExactTransfer.pushExact(assets[j], receiver, amounts[j]);
        }
    }

    /// @dev Checks every registration rule and forfeits a stale registration, without creating the new one.
    /// @return nonce The live Transfer Nonce to record.
    /// @return weight The live multiplier to record as Weight.
    function _prepareRegistration(LibRouterStorage.Layout storage l, uint256 operatorId, uint64 trackingStartedAt)
        private
        returns (uint64 nonce, uint16 weight)
    {
        uint64 lastTransferAt;
        (nonce, lastTransferAt) = LibRegistration.transferState(l, operatorId);

        address owner = LibRegistration.readOwner(l, operatorId);
        if (msg.sender != owner) revert NotOperatorOwner(operatorId, msg.sender, owner);
        if (owner == l.operatorVault) revert VaultCannotRegister(operatorId);

        uint64 eligible = LibRegistration.eligibleAt(l, trackingStartedAt, lastTransferAt);
        if (block.timestamp < eligible) revert OperatorNotMature(operatorId, eligible);

        Registration memory existing = l.registrations[operatorId];
        if (existing.weight != 0) {
            (RegistrationStatus current,) = LibRegistration.status(l, operatorId, existing);
            if (current == RegistrationStatus.Valid) revert AlreadyRegistered(operatorId);
            LibRegistration.forfeit(l, operatorId, existing);
        }
        weight = LibRegistration.readMultiplier(l, operatorId);
    }

    /// @dev The caller was checked as the owner when preparing. A repeated ID in a batch finds the registration
    /// created by its first occurrence.
    function _register(LibRouterStorage.Layout storage l, uint256 operatorId, uint64 nonce, uint16 weight) private {
        if (l.registrations[operatorId].weight != 0) revert AlreadyRegistered(operatorId);
        LibRegistration.register(l, operatorId, msg.sender, nonce, weight);
    }

    /// @dev An upgrade collects Genesis fees first, so the new Weight never shares in fees that accrued before it.
    /// Nothing reaches the router's fee attribution between two upgrades in one call, so a batch collects at most
    /// once: `feesCollected` carries that across the batch.
    function _sync(LibRouterStorage.Layout storage l, uint256 operatorId, bool feesCollected)
        private
        returns (SyncResult, bool)
    {
        Registration memory registration = l.registrations[operatorId];
        (RegistrationStatus current, uint16 liveMultiplierBps) = LibRegistration.status(l, operatorId, registration);
        if (current == RegistrationStatus.None) return (SyncResult.NotRegistered, feesCollected);
        if (current == RegistrationStatus.Stale) {
            LibRegistration.forfeit(l, operatorId, registration);
            return (SyncResult.Forfeited, feesCollected);
        }
        if (liveMultiplierBps > registration.weight) {
            if (!feesCollected) LibGenesisFees.collect(l);
            LibRegistration.upgrade(l, operatorId, liveMultiplierBps);
            return (SyncResult.Upgraded, true);
        }
        return (SyncResult.Unchanged, feesCollected);
    }

    /// @return claimable True when the registration is valid and owned by the caller; false when it was forfeited.
    function _syncOwned(LibRouterStorage.Layout storage l, uint256 operatorId, bool feesCollected)
        private
        returns (bool claimable, bool)
    {
        SyncResult result;
        (result, feesCollected) = _sync(l, operatorId, feesCollected);
        if (result == SyncResult.NotRegistered) revert NotRegistered(operatorId);
        if (result == SyncResult.Forfeited) return (false, feesCollected);
        address owner = l.registrations[operatorId].owner;
        if (msg.sender != owner) revert NotOperatorOwner(operatorId, msg.sender, owner);
        return (true, feesCollected);
    }

    function _take(
        LibRouterStorage.Layout storage l,
        uint256 operatorId,
        address asset,
        RewardBook storage book,
        address receiver
    ) private returns (uint256 amount) {
        LibRewards.settle(l, operatorId, asset, book, l.registrations[operatorId].weight);
        OperatorAssetState storage state = l.operatorAssets[operatorId][asset];
        amount = state.accrued;
        if (amount == 0) return 0;
        state.accrued = 0;
        emit OperatorRewardsClaimed(operatorId, msg.sender, asset, receiver, amount);
    }

    function _requireTracking(LibRouterStorage.Layout storage l) private view returns (uint64 trackingStartedAt) {
        bool active;
        (active, trackingStartedAt) = LibRegistration.trackingActive(l);
        if (!active) revert TransferTrackingUnavailable();
    }

    function _requireBatch(uint256 size) private pure {
        if (size == 0 || size > RouterConstants.MAX_OPERATOR_BATCH) revert InvalidBatchSize(size);
    }

    function _validateReceiver(address receiver) private view {
        if (receiver == address(0) || receiver == address(this)) revert InvalidReceiver(receiver);
    }
}
