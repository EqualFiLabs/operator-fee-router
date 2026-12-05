// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

/// @notice EIP-2535 cut action.
enum FacetCutAction {
    Add,
    Replace,
    Remove
}

/// @notice EIP-2535 cut instruction.
struct FacetCut {
    address facetAddress;
    FacetCutAction action;
    bytes4[] functionSelectors;
}

/// @notice EIP-2535 loupe record.
struct Facet {
    address facetAddress;
    bytes4[] functionSelectors;
}

/// @notice Registration validity as observed against live Statics state.
enum RegistrationStatus {
    None,
    Valid,
    Stale
}

/// @notice Outcome of synchronizing one Operator.
enum SyncResult {
    NotRegistered,
    Unchanged,
    Upgraded,
    Forfeited
}

/// @notice Snapshot taken when an owner registers an Operator. `weight == 0` means no registration.
struct Registration {
    address owner;
    uint64 nonce;
    uint16 weight;
}

/// @notice Per-asset reward accounting.
/// @dev The held forfeiture never exceeds the liability (<= 2^96 - 1) and its remainder is below RAY (< 2^90), so
/// both share one slot.
struct RewardBook {
    uint256 indexRay;
    uint256 indexRemainder;
    uint256 totalAdded;
    uint256 totalClaimed;
    uint256 liability;
    uint128 heldForfeiture;
    uint128 heldForfeitureRemainderRay;
    bool registered;
    bool depositsEnabled;
}

/// @notice Transfer record kept while the router is the activation registry's consumer.
struct TransferState {
    uint64 nonce;
    uint64 lastTransferAt;
}

/// @notice Per-Operator, per-asset settlement state.
/// @dev The remainder is below RAY (< 2^90) and accrued never exceeds the asset's liability (<= 2^96 - 1), so both
/// share one slot.
struct OperatorAssetState {
    uint256 checkpointRay;
    uint128 settlementRemainderRay;
    uint128 accrued;
}

library RouterConstants {
    uint256 internal constant RAY = 1e27;
    uint256 internal constant BPS = 10_000;
    uint256 internal constant COLLECTION_SIZE = 5_555;
    uint256 internal constant MAX_REWARD_ASSETS = 64;
    uint8 internal constant MAX_REWARD_ASSET_DECIMALS = 18;
    /// @dev Per-asset liability bound inherited from V1; keeps every index numerator below 2^187.
    uint256 internal constant MAX_OUTSTANDING_REWARD_UNITS = type(uint96).max;
    uint16 internal constant MIN_MULTIPLIER_BPS = 10_000;
    uint16 internal constant MAX_MULTIPLIER_BPS = 12_500;
    uint64 internal constant DEFAULT_MATURITY_DELAY = 6 hours;
    uint64 internal constant MIN_MATURITY_DELAY = 1 hours;
    uint64 internal constant MAX_MATURITY_DELAY = 14 days;
    uint256 internal constant MAX_OPERATOR_BATCH = 32;
    bytes32 internal constant PROPOSER_ROLE = keccak256("PROPOSER_ROLE");
}
