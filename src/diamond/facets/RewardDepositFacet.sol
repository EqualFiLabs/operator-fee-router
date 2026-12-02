// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRewardDeposits} from "../interfaces/IRewardDeposits.sol";
import {LibExactTransfer} from "../libraries/LibExactTransfer.sol";
import {LibRewards} from "../libraries/LibRewards.sol";
import {LibRouterStorage} from "../libraries/LibRouterStorage.sol";
import {RewardBook, RouterConstants} from "../shared/RouterTypes.sol";
import {RouterModifiers} from "./RouterModifiers.sol";

/// @notice Contributor deposits and held-forfeiture release. Deposits never touch individual registrations.
contract RewardDepositFacet is IRewardDeposits, RouterModifiers {
    function addRewards(address asset, uint256 amount) external nonReentrant {
        LibRouterStorage.Layout storage l = LibRouterStorage.layout();
        RewardBook storage book = LibRewards.registeredBook(l, asset);
        if (!book.depositsEnabled) revert RewardAssetDisabled(asset);
        if (amount == 0) revert ZeroAmount();
        uint256 liability = book.liability;
        if (amount > RouterConstants.MAX_OUTSTANDING_REWARD_UNITS - liability) {
            revert RewardLiabilityLimitExceeded(asset, liability, amount, RouterConstants.MAX_OUTSTANDING_REWARD_UNITS);
        }
        uint256 denominator = l.totalWeight;
        if (denominator == 0) revert ZeroEffectiveWeight();

        LibExactTransfer.pullExact(asset, msg.sender, amount);
        LibRewards.distribute(l, asset, book, amount, 0);
        book.totalAdded += amount;
        book.liability = liability + amount;
        emit RewardsAdded(msg.sender, asset, amount, denominator, book.indexRay);
    }

    /// @notice Indexes an asset's held forfeiture across current Total Weight. Works for claim-only assets.
    function redistributeHeldForfeiture(address asset)
        external
        nonReentrant
        returns (uint256 amount, uint256 remainderRay)
    {
        LibRouterStorage.Layout storage l = LibRouterStorage.layout();
        RewardBook storage book = LibRewards.registeredBook(l, asset);
        amount = book.heldForfeiture;
        remainderRay = book.heldForfeitureRemainderRay;
        if (amount == 0 && remainderRay == 0) revert NoHeldForfeiture(asset);
        if (l.totalWeight == 0) revert ZeroEffectiveWeight();
        LibRewards.distribute(l, asset, book, 0, 0);
    }

    /// @notice V1 compatibility: there is no bootstrap, so the router is ready once initialized.
    function bootstrapFinalized() external view returns (bool) {
        return LibRouterStorage.layout().initialized;
    }

    /// @notice Total registered Weight, including stale registrations not yet processed.
    function totalEffectiveWeight() external view returns (uint256) {
        return LibRouterStorage.layout().totalWeight;
    }
}
