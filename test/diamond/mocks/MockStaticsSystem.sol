// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @dev Stand-in for the Statics Genesis vault.
contract MockGenesisVault {}

interface IMockRecoveryDistributor {
    function migratePendingGenesisRecovery(address successor) external returns (uint256 amount);
}

/// @dev Statics fee receiver: two-step distributor handoff, harvest attribution and claim-based payout, as deployed.
contract MockFeeReceiver {
    address public immutable statics;
    address public immutable numeraire;
    address public activeDistributor;
    address public pendingDistributor;
    mapping(address distributor => mapping(address asset => uint256 amount)) public distributorClaimable;
    mapping(address asset => uint256 amount) private _unharvested;
    uint256 public harvestCount;

    constructor(address statics_, address numeraire_) {
        statics = statics_;
        numeraire = numeraire_;
    }

    function proposeDistributor(address distributor) external {
        pendingDistributor = distributor;
    }

    function acceptDistributor() external {
        require(msg.sender == pendingDistributor, "pending");
        address previous = activeDistributor;
        if (previous != address(0)) {
            _harvest(previous);
            IMockRecoveryDistributor(previous).migratePendingGenesisRecovery(msg.sender);
        }
        activeDistributor = msg.sender;
        delete pendingDistributor;
    }

    /// @dev Test hook: pool fees waiting to be harvested. The tokens must already be held here.
    function accrueFees(address asset, uint256 amount) external {
        _unharvested[asset] += amount;
    }

    function harvest() external returns (uint256 staticsAmount, uint256 numeraireAmount) {
        require(activeDistributor != address(0), "inactive");
        ++harvestCount;
        return _harvest(activeDistributor);
    }

    function claimDistributorFees(address asset, address receiver) external returns (uint256 amount) {
        amount = distributorClaimable[msg.sender][asset];
        require(amount != 0, "none");
        delete distributorClaimable[msg.sender][asset];
        IERC20(asset).transfer(receiver, amount);
    }

    function _harvest(address distributor) private returns (uint256 staticsAmount, uint256 numeraireAmount) {
        staticsAmount = _unharvested[statics];
        numeraireAmount = _unharvested[numeraire];
        delete _unharvested[statics];
        delete _unharvested[numeraire];
        distributorClaimable[distributor][statics] += staticsAmount;
        distributorClaimable[distributor][numeraire] += numeraireAmount;
    }
}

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
    address public pendingConsumer;
    mapping(uint256 genesisId => uint8 tier) public tierOf;
    mapping(uint256 genesisId => uint16 multiplier) private _override;

    constructor(address collection) {
        genesisCollection = collection;
    }

    /// @dev Test hook: moves the consumer without the handoff.
    function setActiveConsumer(address consumer) external {
        activeConsumer = consumer;
    }

    function proposeConsumer(address consumer) external {
        pendingConsumer = consumer;
    }

    function acceptConsumer() external {
        require(msg.sender == pendingConsumer, "pending");
        activeConsumer = msg.sender;
        delete pendingConsumer;
    }

    function activate(uint256 genesisId, uint8 tier) external {
        require(tier > tierOf[genesisId] && tier <= 5, "tier");
        if (activeConsumer != address(0)) {
            address owner = MockGenesisCollection(genesisCollection).ownerOf(genesisId);
            IMockTransitionConsumer(activeConsumer)
                .onGenesisTransition(genesisId, owner, owner, multiplierBps(genesisId), multiplierForTier(tier));
        }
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
