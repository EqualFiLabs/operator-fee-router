// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {OperatorFeeRouter} from "./OperatorFeeRouter.sol";
import {IGenesisTransitionSource, IOperatorTransitionReceiver} from "./interfaces/IGenesisTransitionSource.sol";

interface IGenesisConsumerRegistry {
    function activeConsumer() external view returns (address);
}

interface IGenesisProtocolBinding {
    function protocol() external view returns (address);
}

/// @notice Indexes rewards over enrolled Operators, removing weight atomically on transfer.
contract OperatorFeeRouterV2 is OperatorFeeRouter, IOperatorTransitionReceiver {
    IGenesisTransitionSource public immutable genesisTransitionSource;
    uint64 public immutable transferTrackingStartedAt;

    mapping(uint256 operatorId => uint64 nonce) public syncedTransferNonce;

    error GenesisTrackingUnavailable();
    error OperatorSnapshotMismatch(uint256 operatorId);

    constructor(address collection, address registry, address vault, address timelock, address transitionSource)
        OperatorFeeRouter(collection, registry, vault, timelock)
    {
        _requireContract(transitionSource);
        IGenesisTransitionSource source = IGenesisTransitionSource(transitionSource);
        uint64 startedAt = source.genesisTransferTrackingStartedAt();
        if (
            startedAt == 0 || uint256(startedAt) > block.timestamp || source.genesisCollection() != collection
                || source.genesisRecoveryVault() != vault
                || IGenesisConsumerRegistry(registry).activeConsumer() != transitionSource
                || IGenesisProtocolBinding(collection).protocol() != transitionSource
        ) revert GenesisTrackingUnavailable();
        genesisTransitionSource = source;
        transferTrackingStartedAt = startedAt;
    }

    function MAX_REWARD_ASSETS() public pure override returns (uint256) {
        return 4;
    }

    function registerRewardAsset(address asset) public override {
        _requireOperational();
        if (!bootstrapFinalized) revert BootstrapNotFinalized();
        super.registerRewardAsset(asset);
    }

    /// @dev Called before the NFT and registry persist their new owner and multiplier. Do not
    /// read canonical owner/tier or call reward tokens here.
    function onOperatorTransition(
        uint256 operatorId,
        address previousOwner,
        address nextOwner,
        uint16 previousMultiplierBps,
        uint16 nextMultiplierBps,
        uint64 nonce
    ) external nonReentrant returns (bytes4) {
        if (msg.sender != address(genesisTransitionSource)) revert Unauthorized(msg.sender);
        OperatorState storage state = operatorState[operatorId];
        if (!state.initialized) return IOperatorTransitionReceiver.onOperatorTransition.selector;

        uint64 previousNonce = syncedTransferNonce[operatorId];
        bool transferred = previousOwner != nextOwner;
        if (
            previousOwner != state.syncedOwner || previousMultiplierBps != state.syncedMultiplierBps
                || uint256(nonce) != uint256(previousNonce) + (transferred ? 1 : 0)
        ) revert OperatorSnapshotMismatch(operatorId);
        if (nextMultiplierBps < MIN_MULTIPLIER_BPS || nextMultiplierBps > MAX_MULTIPLIER_BPS) {
            revert InvalidMultiplier(nextMultiplierBps);
        }

        uint16 previousWeight = state.effectiveWeight;
        uint16 nextWeight = 0;
        if (transferred) {
            if (previousWeight != 0) _forfeitAndRedistribute(operatorId, previousWeight);
            state.syncedOwner = nextOwner;
            syncedTransferNonce[operatorId] = nonce;
        } else if (previousWeight != 0) {
            _settleAll(operatorId, previousWeight);
            nextWeight = nextMultiplierBps;
            totalEffectiveWeight = totalEffectiveWeight - previousWeight + nextWeight;
        }
        state.syncedMultiplierBps = nextMultiplierBps;
        state.effectiveWeight = nextWeight;

        if (nextWeight != previousWeight) {
            emit OperatorWeightChanged(operatorId, previousWeight, nextWeight, totalEffectiveWeight);
        }
        emit OperatorSynced(
            operatorId,
            previousOwner,
            nextOwner,
            previousMultiplierBps,
            nextMultiplierBps,
            previousWeight,
            nextWeight,
            transferred ? SyncKind.Transfer : SyncKind.Activation
        );
        return IOperatorTransitionReceiver.onOperatorTransition.selector;
    }

    /// @notice Returns zero for the earliest enrollment time when the vault holds the Operator.
    function operatorEligibility(uint256 operatorId) external view returns (uint256 eligibleAt, bool enrolled) {
        _requireOperational();
        OperatorState storage state = _requireInitialized(operatorId);
        uint64 lastTransferAt = _checkedTransferTime(operatorId, state);
        if (state.syncedOwner == operatorVault) return (0, false);
        return (_eligibleAt(lastTransferAt), state.effectiveWeight != 0);
    }

    function _requireOperational() internal view override {
        IGenesisTransitionSource source = genesisTransitionSource;
        if (
            IGenesisConsumerRegistry(address(activationRegistry)).activeConsumer() != address(source)
                || source.genesisOperatorFeeRouter() != address(this)
                || source.genesisTransferTrackingStartedAt() != transferTrackingStartedAt
        ) revert GenesisTrackingUnavailable();
    }

    function _bootstrapOperator(uint256 operatorId) internal override {
        (address owner, uint16 multiplier) = _readCanonical(operatorId);
        (uint64 nonce, uint64 lastTransferAt) = genesisTransitionSource.genesisTransferState(operatorId);
        if (nonce != 0) syncedTransferNonce[operatorId] = nonce;
        uint16 weight = owner != operatorVault && block.timestamp >= _eligibleAt(lastTransferAt) ? multiplier : 0;
        _initializeOperator(operatorId, owner, multiplier, weight);
    }

    function _syncOperator(uint256 operatorId) internal override returns (SyncKind kind) {
        OperatorState storage state = operatorState[operatorId];
        uint64 lastTransferAt = _checkedTransferTime(operatorId, state);
        address owner = state.syncedOwner;
        if (owner == operatorVault || state.effectiveWeight != 0 || block.timestamp < _eligibleAt(lastTransferAt)) {
            return SyncKind.Noop;
        }

        // Advance every checkpoint with zero weight before enrolling in future index changes.
        _settleAll(operatorId, 0);
        uint16 multiplier = state.syncedMultiplierBps;
        state.effectiveWeight = multiplier;
        totalEffectiveWeight += multiplier;
        emit OperatorWeightChanged(operatorId, 0, multiplier, totalEffectiveWeight);
        emit OperatorSynced(operatorId, owner, owner, multiplier, multiplier, 0, multiplier, SyncKind.Enrollment);
        return SyncKind.Enrollment;
    }

    function _canPreviewOperator(uint256 operatorId, OperatorState storage state)
        internal
        view
        override
        returns (bool)
    {
        (uint64 nonce,) = genesisTransitionSource.genesisTransferState(operatorId);
        return state.effectiveWeight != 0 && _matchesCanonical(operatorId, state, nonce);
    }

    function _validateForfeitureSnapshot(uint256 operatorId, OperatorState storage state) internal view override {
        _checkedTransferTime(operatorId, state);
    }

    function _checkedTransferTime(uint256 operatorId, OperatorState storage state) private view returns (uint64) {
        (uint64 nonce, uint64 lastTransferAt) = genesisTransitionSource.genesisTransferState(operatorId);
        if (!_matchesCanonical(operatorId, state, nonce)) revert OperatorSnapshotMismatch(operatorId);
        return lastTransferAt;
    }

    function _matchesCanonical(uint256 operatorId, OperatorState storage state, uint64 nonce)
        private
        view
        returns (bool)
    {
        if (nonce != syncedTransferNonce[operatorId]) return false;
        (address owner, uint16 multiplier) = _readCanonical(operatorId);
        return owner == state.syncedOwner && multiplier == state.syncedMultiplierBps;
    }

    function _eligibleAt(uint64 lastTransferAt) private view returns (uint256) {
        return uint256(lastTransferAt == 0 ? transferTrackingStartedAt : lastTransferAt) + 1;
    }
}
