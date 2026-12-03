// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

/// @dev Stand-in for the Statics Genesis vault.
contract MockGenesisVault {}

/// @dev Authority that answers `hasRole` from a configurable proposer set.
contract MockRoleAuthority {
    mapping(bytes32 role => mapping(address account => bool granted)) public hasRole;

    function grant(bytes32 role, address account) external {
        hasRole[role][account] = true;
    }
}

/// @dev Minimal Genesis collection: owner-changing transfers call the registry hook first, as Statics does.
contract MockGenesisCollection {
    uint256 public constant COLLECTION_SIZE = 5_555;

    address public immutable vault;
    address public activationRegistry;
    mapping(uint256 genesisId => address owner) private _ownerOf;

    constructor(address vault_) {
        vault = vault_;
    }

    function bindActivationRegistry(address registry) external {
        require(activationRegistry == address(0), "bound");
        activationRegistry = registry;
    }

    function ownerOf(uint256 genesisId) public view returns (address) {
        require(genesisId >= 1 && genesisId <= COLLECTION_SIZE, "nonexistent");
        address owner = _ownerOf[genesisId];
        return owner == address(0) ? vault : owner;
    }

    function transfer(uint256 genesisId, address to) external {
        address from = ownerOf(genesisId);
        if (from != to) MockActivationRegistry(activationRegistry).onGenesisTransfer(genesisId, from, to);
        _ownerOf[genesisId] = to;
    }
}

interface IMockTransitionConsumer {
    function onGenesisTransition(
        uint256 genesisId,
        address previousOwner,
        address nextOwner,
        uint16 previousMultiplierBps,
        uint16 nextMultiplierBps
    ) external;
}

/// @dev Registry with tiers that reset on transfer and a single transition consumer.
contract MockActivationRegistry {
    address public immutable genesisCollection;
    address public activeConsumer;
    mapping(uint256 genesisId => uint8 tier) public tierOf;
    mapping(uint256 genesisId => uint16 multiplier) private _override;

    constructor(address collection) {
        genesisCollection = collection;
    }

    function setActiveConsumer(address consumer) external {
        activeConsumer = consumer;
    }

    function activate(uint256 genesisId, uint8 tier) external {
        require(tier > tierOf[genesisId] && tier <= 5, "tier");
        tierOf[genesisId] = tier;
    }

    /// @dev Forces an arbitrary multiplier, including out-of-range values, for failure tests.
    function setMultiplierOverride(uint256 genesisId, uint16 multiplier) external {
        _override[genesisId] = multiplier;
    }

    function multiplierForTier(uint8 tier) public pure returns (uint16) {
        return 10_000 + uint16(tier) * 500;
    }

    function multiplierBps(uint256 genesisId) public view returns (uint16) {
        uint16 forced = _override[genesisId];
        return forced != 0 ? forced : multiplierForTier(tierOf[genesisId]);
    }

    function onGenesisTransfer(uint256 genesisId, address previousOwner, address nextOwner) external {
        require(msg.sender == genesisCollection, "collection");
        uint16 previous = multiplierBps(genesisId);
        if (activeConsumer != address(0)) {
            IMockTransitionConsumer(activeConsumer)
                .onGenesisTransition(genesisId, previousOwner, nextOwner, previous, multiplierForTier(0));
        }
        delete tierOf[genesisId];
        delete _override[genesisId];
    }
}

/// @dev Statics Diamond transfer tracking: per-token nonce and last transfer time, plus failure modes.
contract MockStaticsDiamond is IMockTransitionConsumer {
    enum Mode {
        Normal,
        Revert,
        Malformed,
        BurnGas,
        Oversized
    }

    address public immutable genesisCollection;
    address public immutable genesisRecoveryVault;
    uint64 public trackingStartedAt;
    Mode public mode;

    struct TransferState {
        uint64 nonce;
        uint64 lastTransferAt;
    }

    mapping(uint256 genesisId => TransferState state) private _transfers;

    constructor(address collection, address vault) {
        genesisCollection = collection;
        genesisRecoveryVault = vault;
    }

    function startTracking() external {
        trackingStartedAt = uint64(block.timestamp);
    }

    function setMode(Mode mode_) external {
        mode = mode_;
    }

    function setNonce(uint256 genesisId, uint64 nonce) external {
        _transfers[genesisId].nonce = nonce;
    }

    function onGenesisTransition(uint256 genesisId, address previousOwner, address nextOwner, uint16, uint16) external {
        if (previousOwner == nextOwner) return;
        TransferState storage state = _transfers[genesisId];
        ++state.nonce;
        state.lastTransferAt = uint64(block.timestamp);
    }

    function genesisTransferTrackingStartedAt() external view returns (uint64) {
        _failureMode();
        return trackingStartedAt;
    }

    function genesisTransferState(uint256 genesisId) external view returns (uint64 nonce, uint64 lastTransferAt) {
        _failureMode();
        TransferState storage state = _transfers[genesisId];
        return (state.nonce, state.lastTransferAt);
    }

    function _failureMode() private view {
        Mode current = mode;
        if (current == Mode.Revert) revert("tracking down");
        if (current == Mode.BurnGas) {
            while (true) {}
        }
        if (current == Mode.Malformed) {
            assembly ("memory-safe") {
                mstore(0, 1)
                return(0, 31)
            }
        }
        if (current == Mode.Oversized) {
            // About 57k gas of memory expansion here, within the router's 100k cap.
            assembly ("memory-safe") {
                return(0, 150000)
            }
        }
    }
}
