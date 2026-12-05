// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IDiamondCut} from "../interfaces/IDiamondCut.sol";
import {IDiamondLoupe} from "../interfaces/IDiamondLoupe.sol";
import {IOperators} from "../interfaces/IOperators.sol";
import {IRewardAssets} from "../interfaces/IRewardAssets.sol";
import {IRewardDeposits} from "../interfaces/IRewardDeposits.sol";
import {IRouterGovernance} from "../interfaces/IRouterGovernance.sol";
import {IRouterViews} from "../interfaces/IRouterViews.sol";

/// @notice Single source of each facet's selector set, shared by deployment and tests.
library RouterSelectors {
    function diamondCut() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](1);
        s[0] = IDiamondCut.diamondCut.selector;
    }

    function diamondLoupe() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](5);
        s[0] = IDiamondLoupe.facets.selector;
        s[1] = IDiamondLoupe.facetFunctionSelectors.selector;
        s[2] = IDiamondLoupe.facetAddresses.selector;
        s[3] = IDiamondLoupe.facetAddress.selector;
        s[4] = IERC165.supportsInterface.selector;
    }

    function governance() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](10);
        s[0] = IRouterGovernance.authority.selector;
        s[1] = IRouterGovernance.pendingAuthority.selector;
        s[2] = IRouterGovernance.nominateAuthority.selector;
        s[3] = IRouterGovernance.cancelAuthorityTransfer.selector;
        s[4] = IRouterGovernance.acceptAuthority.selector;
        s[5] = IRouterGovernance.renounceAuthority.selector;
        s[6] = IRouterGovernance.finalize.selector;
        s[7] = IRouterGovernance.finalized.selector;
        s[8] = IRouterGovernance.setMaturityDelay.selector;
        s[9] = IRouterGovernance.maturityDelay.selector;
    }

    function rewardAssets() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](14);
        s[0] = IRewardAssets.registerRewardAsset.selector;
        s[1] = IRewardAssets.setRewardAssetEnabled.selector;
        s[2] = IRewardAssets.deregisterRewardAsset.selector;
        s[3] = IRewardAssets.recoverSurplus.selector;
        s[4] = IRewardAssets.isRewardAsset.selector;
        s[5] = IRewardAssets.rewardAssetEnabled.selector;
        s[6] = IRewardAssets.isRewardAssetDeregistered.selector;
        s[7] = IRewardAssets.expiredRewards.selector;
        s[8] = IRewardAssets.rewardAssetCount.selector;
        s[9] = IRewardAssets.rewardAssetAt.selector;
        s[10] = IRewardAssets.rewardAssets.selector;
        s[11] = IRewardAssets.rewardBook.selector;
        s[12] = IRewardAssets.heldForfeiture.selector;
        s[13] = IRewardAssets.availableSurplus.selector;
    }

    function rewardDeposits() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](4);
        s[0] = IRewardDeposits.addRewards.selector;
        s[1] = IRewardDeposits.redistributeHeldForfeiture.selector;
        s[2] = IRewardDeposits.bootstrapFinalized.selector;
        s[3] = IRewardDeposits.totalEffectiveWeight.selector;
    }

    function operators() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](6);
        s[0] = IOperators.registerOperator.selector;
        s[1] = IOperators.registerOperators.selector;
        s[2] = IOperators.syncOperator.selector;
        s[3] = IOperators.syncOperators.selector;
        s[4] = IOperators.claimOperatorRewards.selector;
        s[5] = IOperators.claimOperatorRewardsBatch.selector;
    }

    function views() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](21);
        s[0] = IRouterViews.registrationOf.selector;
        s[1] = IRouterViews.registrationStatus.selector;
        s[2] = IRouterViews.effectiveWeight.selector;
        s[3] = IRouterViews.eligibleAt.selector;
        s[4] = IRouterViews.pendingOperatorRewards.selector;
        s[5] = IRouterViews.pendingOperatorRewardsAll.selector;
        s[6] = IRouterViews.transferTrackingAvailable.selector;
        s[7] = IRouterViews.operatorCollection.selector;
        s[8] = IRouterViews.activationRegistry.selector;
        s[9] = IRouterViews.operatorVault.selector;
        s[10] = IRouterViews.staticsDiamond.selector;
        s[11] = IRouterViews.RAY.selector;
        s[12] = IRouterViews.COLLECTION_SIZE.selector;
        s[13] = IRouterViews.MAX_REWARD_ASSETS.selector;
        s[14] = IRouterViews.MAX_REWARD_ASSET_DECIMALS.selector;
        s[15] = IRouterViews.MAX_OUTSTANDING_REWARD_UNITS.selector;
        s[16] = IRouterViews.MIN_MULTIPLIER_BPS.selector;
        s[17] = IRouterViews.MAX_MULTIPLIER_BPS.selector;
        s[18] = IRouterViews.MIN_MATURITY_DELAY.selector;
        s[19] = IRouterViews.MAX_MATURITY_DELAY.selector;
        s[20] = IRouterViews.MAX_OPERATOR_BATCH.selector;
    }
}
