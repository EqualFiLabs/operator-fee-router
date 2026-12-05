// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {LibDiamond} from "../../src/diamond/libraries/LibDiamond.sol";
import {FacetCut} from "../../src/diamond/shared/RouterTypes.sol";

interface IRehearsalRouter {
    function registrationOf(uint256 operatorId) external view returns (address owner, uint64 nonce, uint16 weight);
    function registrationStatus(uint256 operatorId) external view returns (uint8);
    function effectiveWeight(uint256 operatorId) external view returns (uint256);
    function pendingOperatorRewards(uint256 operatorId, address asset) external view returns (uint256);
}

interface IRehearsalCollection {
    function ownerOf(uint256 id) external view returns (address);
    function locked(uint256 id) external view returns (bool);
}

interface IRehearsalRegistry {
    function tierOf(uint256 id) external view returns (uint8);
    function multiplierBps(uint256 id) external view returns (uint16);
    function acceptConsumer() external;
}

interface IRehearsalFeeReceiver {
    function acceptDistributor() external;
}

/// @dev Read-only observer for the fork rehearsal. Never installed in the router or a deployed Genesis contract.
contract DiamondRehearsalProbe {
    uint256 internal constant COLLECTION_SIZE = 5_555;

    struct Totals {
        uint256 weight;
        uint256 registered;
        uint256 stale;
        uint256[] pending;
    }

    /// @notice Sums every Operator's Weight and, for each asset, the pending rewards of every registration.
    function scan(IRehearsalRouter router, address[] calldata assets) external view returns (Totals memory totals) {
        totals.pending = new uint256[](assets.length);
        for (uint256 id = 1; id <= COLLECTION_SIZE; ++id) {
            totals.weight += router.effectiveWeight(id);
            (address owner,,) = router.registrationOf(id);
            if (owner == address(0)) continue;
            ++totals.registered;
            if (router.registrationStatus(id) == 2) ++totals.stale;
            for (uint256 i; i < assets.length; ++i) {
                totals.pending[i] += router.pendingOperatorRewards(id, assets[i]);
            }
        }
    }

    /// @notice The first Operator from `start` that `holder` owns, or zero.
    function firstHeldBy(IRehearsalCollection collection, address holder, uint256 start)
        external
        view
        returns (uint256)
    {
        for (uint256 id = start; id <= COLLECTION_SIZE; ++id) {
            if (collection.ownerOf(id) == holder) return id;
        }
        return 0;
    }

    /// @notice Unlocked Operators outside the vault whose owners have no code, at most `maxTier`, from `start`.
    function freeOperators(
        IRehearsalCollection collection,
        IRehearsalRegistry registry,
        address vault,
        uint256 start,
        uint256 limit,
        uint8 maxTier
    ) external view returns (uint256[] memory ids, address[] memory owners, uint16[] memory multipliers) {
        ids = new uint256[](limit);
        owners = new address[](limit);
        multipliers = new uint16[](limit);
        uint256 found;
        for (uint256 id = start; id <= COLLECTION_SIZE && found < limit; ++id) {
            address owner = collection.ownerOf(id);
            if (owner == vault || owner.code.length != 0 || collection.locked(id)) continue;
            if (registry.tierOf(id) > maxTier) continue;
            ids[found] = id;
            owners[found] = owner;
            multipliers[found] = registry.multiplierBps(id);
            ++found;
        }
        assembly ("memory-safe") {
            mstore(ids, found)
            mstore(owners, found)
            mstore(multipliers, found)
        }
    }
}

/// @dev Takes the activation registry's consumer role from the router, to rehearse the role moving away.
contract RehearsalStandInConsumer {
    uint256 public transitions;

    function accept(IRehearsalRegistry registry) external {
        registry.acceptConsumer();
    }

    function onGenesisTransition(uint256, address, address, uint16, uint16) external {
        ++transitions;
    }
}

/// @dev Takes the fee receiver's distributor role from the router and records the recovery handed to it.
contract RehearsalSuccessorDistributor {
    address public immutable genesisRecoveryVault;
    address public immutable genesisRecoveryAsset;
    uint256 public received;

    constructor(address vault, address statics) {
        genesisRecoveryVault = vault;
        genesisRecoveryAsset = statics;
    }

    function accept(IRehearsalFeeReceiver feeReceiver) external {
        feeReceiver.acceptDistributor();
    }

    function genesisRecoveryReady() external pure returns (bool) {
        return true;
    }

    function acceptPendingGenesisRecovery(uint256 amount) external {
        received += amount;
    }
}

/// @dev An extra facet, added and removed through the timelock to rehearse the cut path.
contract RehearsalExtraFacet {
    function rehearsalPing() external pure returns (bytes32) {
        return keccak256("operator fee router rehearsal");
    }
}

/// @dev A faulty upgrade: its transfer callback reverts, which would block every Operator transfer.
contract RehearsalBrokenTransitionFacet {
    function onGenesisTransition(uint256, address, address, uint16, uint16) external pure {
        revert("transition disabled");
    }
}

/// @dev A hostile facet that reaches the cut library without the authority check. Installing it before Finalization
/// must not let it cut afterwards.
contract RehearsalCutCallerFacet {
    function rehearsalCut(FacetCut[] calldata cuts) external {
        LibDiamond.diamondCut(cuts, address(0), "");
    }
}
