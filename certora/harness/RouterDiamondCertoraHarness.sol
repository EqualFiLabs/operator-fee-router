// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {GenesisFacet} from "../../src/diamond/facets/GenesisFacet.sol";
import {GovernanceFacet} from "../../src/diamond/facets/GovernanceFacet.sol";
import {OperatorFacet} from "../../src/diamond/facets/OperatorFacet.sol";
import {RewardAssetFacet} from "../../src/diamond/facets/RewardAssetFacet.sol";
import {RewardDepositFacet} from "../../src/diamond/facets/RewardDepositFacet.sol";
import {RouterViewFacet} from "../../src/diamond/facets/RouterViewFacet.sol";
import {LibDiamond} from "../../src/diamond/libraries/LibDiamond.sol";
import {LibGuard} from "../../src/diamond/libraries/LibGuard.sol";
import {LibRewards} from "../../src/diamond/libraries/LibRewards.sol";
import {LibRouterStorage} from "../../src/diamond/libraries/LibRouterStorage.sol";
import {RouterConstants} from "../../src/diamond/shared/RouterTypes.sol";

/// @notice Every router facet in one contract, sharing the Diamond's namespaced storage as the deployed Diamond does.
/// @dev The cut and loupe facets are left out: they hold no accounting. Collection, registry and fee-receiver calls
/// are summarized in the specs, so accounting properties are proved for every answer those contracts could give.
contract RouterDiamondCertoraHarness is
    GovernanceFacet,
    RewardAssetFacet,
    RewardDepositFacet,
    OperatorFacet,
    RouterViewFacet,
    GenesisFacet
{
    address public constant rewardA = address(0x2000);
    address public constant rewardB = address(0x3000);

    constructor() {
        LibDiamond.initializeAuthority(address(0x4000));
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        l.operatorCollection = address(0x1000);
        l.activationRegistry = address(0x1000);
        l.operatorVault = address(0x1001);
        l.feeReceiver = address(0x1002);
        l.statics = rewardA;
        l.numeraire = rewardB;
        l.treasury = address(0x5000);
        l.genesisRewardShareBps = 4_000;
        l.maturityDelay = RouterConstants.DEFAULT_MATURITY_DELAY;
        l.reentrancyStatus = LibGuard.NOT_ENTERED;
        l.initialized = true;
    }

    function formalReentrancyEntered() external view returns (bool) {
        return LibRouterStorage.state().reentrancyStatus != LibGuard.NOT_ENTERED;
    }

    function formalLiability(address asset) external view returns (uint256) {
        return LibRouterStorage.state().books[asset].liability;
    }

    function formalTotalAdded(address asset) external view returns (uint256) {
        return LibRouterStorage.state().books[asset].totalAdded;
    }

    function formalTotalClaimed(address asset) external view returns (uint256) {
        return LibRouterStorage.state().books[asset].totalClaimed;
    }

    function formalIndex(address asset) external view returns (uint256) {
        return LibRouterStorage.state().books[asset].indexRay;
    }

    function formalHeld(address asset) external view returns (uint256) {
        return LibRouterStorage.state().books[asset].heldForfeiture;
    }

    function formalOwner(uint256 operatorId) external view returns (address) {
        return LibRouterStorage.state().registrations[operatorId].owner;
    }

    function formalNonce(uint256 operatorId) external view returns (uint64) {
        return LibRouterStorage.state().registrations[operatorId].nonce;
    }

    function formalWeight(uint256 operatorId) external view returns (uint16) {
        return LibRouterStorage.state().registrations[operatorId].weight;
    }

    function formalAccrued(uint256 operatorId, address asset) external view returns (uint256) {
        return LibRouterStorage.state().operatorAssets[operatorId][asset].accrued;
    }

    function formalNumeraire() external view returns (address) {
        return LibRouterStorage.state().numeraire;
    }

    function formalCutsDisabled() external view returns (bool) {
        return LibDiamond.cutsDisabled();
    }

    /// @dev True when every listed asset is registered, not expired and listed once. Lists longer than the bounded
    /// model (three assets) are outside the proof and report true.
    function formalAssetListLive() external view returns (bool) {
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        uint256 count = l.rewardAssets.length;
        if (count > 3) return true;
        for (uint256 i; i < count; ++i) {
            address asset = l.rewardAssets[i];
            if (!l.books[asset].registered || l.deregistered[asset]) return false;
            for (uint256 j = i + 1; j < count; ++j) {
                if (l.rewardAssets[j] == asset) return false;
            }
        }
        return true;
    }
}

/// @notice Exposes the settlement and remainder arithmetic for isolated proofs.
contract RouterDiamondMathCertoraHarness {
    function settlementDelta(uint16 weight, uint256 indexDeltaRay, uint256 priorRemainderRay)
        external
        pure
        returns (uint256 newlyAccrued, uint256 remainderRay)
    {
        return LibRewards.settlementDelta(weight, indexDeltaRay, priorRemainderRay);
    }

    function addScaled(uint256 amountA, uint256 remainderA, uint256 amountB, uint256 remainderB)
        external
        pure
        returns (uint256 amount, uint256 remainderRay)
    {
        return LibRewards.addScaled(amountA, remainderA, amountB, remainderB);
    }
}
