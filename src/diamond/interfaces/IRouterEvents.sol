// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

/// @notice Events emitted by the Operator Fee Router Diamond for indexers and interfaces.
interface IRouterEvents {
    // Lifecycle and governance
    event RouterInitialized(
        address operatorCollection,
        address activationRegistry,
        address operatorVault,
        address feeReceiver,
        address treasury,
        uint16 genesisRewardShareBps,
        uint64 maturityDelay
    );
    event RouterFinalized();
    event AuthorityTransferNominated(address indexed authority, address indexed nominee);
    event AuthorityTransferCancelled(address indexed authority, address indexed nominee);
    event AuthorityTransferred(address indexed previousAuthority, address indexed newAuthority);
    event AuthorityRenounced(address indexed previousAuthority);
    event MaturityDelayUpdated(uint64 previousDelay, uint64 newDelay);

    // Reward assets
    event RewardAssetRegistered(address indexed asset);
    event RewardAssetEnabled(address indexed asset, bool enabled);
    event RewardAssetDeregistered(address indexed asset, uint256 expiredAmount);
    event SurplusRecovered(address indexed asset, address indexed receiver, uint256 amount);

    // Deposits and indexes
    event RewardsAdded(
        address indexed contributor, address indexed asset, uint256 amount, uint256 totalWeight, uint256 indexRay
    );
    event ForfeitureRedistributed(
        address indexed asset, uint256 amount, uint256 remainderRay, uint256 denominator, uint256 indexRay
    );
    event ForfeitureHeld(
        address indexed asset, uint256 amount, uint256 remainderRay, uint256 heldAmount, uint256 heldRemainderRay
    );
    event HeldForfeitureReleased(address indexed asset, uint256 amount, uint256 remainderRay, uint256 denominator);

    // Genesis roles
    event GenesisConsumerAccepted(uint64 trackingStartedAt);
    event GenesisTransferObserved(uint256 indexed operatorId, uint64 nonce, uint64 transferredAt);
    event GenesisDistributorAccepted();
    event GenesisFeesHarvested(address indexed asset, uint256 amount, uint256 operatorAmount, uint256 treasuryAmount);
    event GenesisRecoveryAccrued(address indexed from, uint256 amount, uint256 operatorAmount, uint256 treasuryAmount);
    event PendingGenesisRecoveryMigrated(address indexed successor, uint256 amount);
    event GenesisRewardShareUpdated(uint16 previousShareBps, uint16 newShareBps);
    event GenesisTreasuryUpdated(address indexed previousTreasury, address indexed newTreasury);

    // Operators
    event OperatorRegistered(
        uint256 indexed operatorId, address indexed owner, uint64 nonce, uint16 weight, uint256 totalWeight
    );
    event OperatorWeightChanged(
        uint256 indexed operatorId, uint16 previousWeight, uint16 currentWeight, uint256 totalWeight
    );
    event OperatorRegistrationForfeited(
        uint256 indexed operatorId, address indexed owner, uint64 nonce, uint16 weight, uint256 totalWeight
    );
    event OperatorRewardsSettled(
        uint256 indexed operatorId,
        address indexed asset,
        uint256 newlyAccrued,
        uint256 totalAccrued,
        uint256 settlementRemainderRay
    );
    event OperatorRewardsForfeited(
        uint256 indexed operatorId, address indexed asset, uint256 amount, uint256 remainderRay
    );
    event OperatorRewardsClaimed(
        uint256 indexed operatorId, address indexed owner, address indexed asset, address receiver, uint256 amount
    );
}
