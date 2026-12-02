// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {LibIndexMath} from "../../libraries/LibIndexMath.sol";
import {IRouterErrors} from "../interfaces/IRouterErrors.sol";
import {IRouterEvents} from "../interfaces/IRouterEvents.sol";
import {OperatorAssetState, RewardBook, RouterConstants} from "../shared/RouterTypes.sol";
import {LibRouterStorage} from "./LibRouterStorage.sol";

/// @notice Index distribution and per-Operator settlement, carried over from V1.
library LibRewards {
    uint256 internal constant RAY = RouterConstants.RAY;

    function registeredBook(LibRouterStorage.Layout storage l, address asset)
        internal
        view
        returns (RewardBook storage book)
    {
        book = l.books[asset];
        if (!book.registered) revert IRouterErrors.RewardAssetNotRegistered(asset);
    }

    /// @notice Moves an Operator's checkpoint to the current index, accruing at `weight`.
    function settle(
        LibRouterStorage.Layout storage l,
        uint256 operatorId,
        address asset,
        RewardBook storage book,
        uint256 weight
    ) internal {
        OperatorAssetState storage state = l.operatorAssets[operatorId][asset];
        uint256 indexRay = book.indexRay;
        uint256 indexDeltaRay = indexRay - state.checkpointRay;
        if (indexDeltaRay == 0) return;

        state.checkpointRay = indexRay;
        if (weight == 0) return;

        (uint256 newlyAccrued, uint256 remainderRay) =
            settlementDelta(weight, indexDeltaRay, state.settlementRemainderRay);
        state.settlementRemainderRay = remainderRay;
        if (newlyAccrued != 0) {
            uint256 accrued = state.accrued + newlyAccrued;
            state.accrued = accrued;
            emit IRouterEvents.OperatorRewardsSettled(operatorId, asset, newlyAccrued, accrued, remainderRay);
        }
    }

    function settleAll(LibRouterStorage.Layout storage l, uint256 operatorId, uint256 weight) internal {
        address[] storage assets = l.rewardAssets;
        uint256 assetCount = assets.length;
        for (uint256 i; i < assetCount; ++i) {
            address asset = assets[i];
            settle(l, operatorId, asset, l.books[asset], weight);
        }
    }

    /// @notice Settlement amount for `weight` over an index delta, carrying a sub-token RAY remainder.
    function settlementDelta(uint256 weight, uint256 indexDeltaRay, uint256 priorRemainderRay)
        internal
        pure
        returns (uint256 newlyAccrued, uint256 remainderRay)
    {
        newlyAccrued = Math.mulDiv(weight, indexDeltaRay, RAY);
        remainderRay = mulmod(weight, indexDeltaRay, RAY);
        if (remainderRay >= RAY - priorRemainderRay) {
            ++newlyAccrued;
            remainderRay -= RAY - priorRemainderRay;
        } else {
            remainderRay += priorRemainderRay;
        }
    }

    /// @notice Indexes `amount` plus any held forfeiture across Total Weight, or holds it when no weight exists.
    /// @dev `remainderRay` must be below RAY. Callers keep `amount` within the asset's liability.
    /// @return moved True when the index moved; false when the value was held.
    function distribute(
        LibRouterStorage.Layout storage l,
        address asset,
        RewardBook storage book,
        uint256 amount,
        uint256 remainderRay
    ) internal returns (bool moved) {
        uint256 heldAmount = book.heldForfeiture;
        uint256 heldRemainderRay = book.heldForfeitureRemainderRay;
        uint256 denominator = l.totalWeight;

        if (denominator == 0) {
            (heldAmount, heldRemainderRay) = addScaled(heldAmount, heldRemainderRay, amount, remainderRay);
            book.heldForfeiture = heldAmount;
            book.heldForfeitureRemainderRay = heldRemainderRay;
            emit IRouterEvents.ForfeitureHeld(asset, amount, remainderRay, heldAmount, heldRemainderRay);
            return false;
        }

        if (heldAmount != 0 || heldRemainderRay != 0) {
            book.heldForfeiture = 0;
            book.heldForfeitureRemainderRay = 0;
            (amount, remainderRay) = addScaled(amount, remainderRay, heldAmount, heldRemainderRay);
            emit IRouterEvents.HeldForfeitureReleased(asset, heldAmount, heldRemainderRay, denominator);
        }

        (uint256 delta, uint256 indexRemainder) =
            LibIndexMath.indexDelta(amount, remainderRay, denominator, book.indexRemainder);
        book.indexRay += delta;
        book.indexRemainder = indexRemainder;
        return true;
    }

    function recordForfeiture(RewardBook storage book, uint256 amount, uint256 remainderRay) internal {
        (book.totalForfeited, book.totalForfeitedRemainderRay) =
            addScaled(book.totalForfeited, book.totalForfeitedRemainderRay, amount, remainderRay);
    }

    /// @notice Adds two (whole, RAY-fraction) pairs whose fractions are each below RAY.
    function addScaled(uint256 amountA, uint256 remainderA, uint256 amountB, uint256 remainderB)
        internal
        pure
        returns (uint256 amount, uint256 remainderRay)
    {
        amount = amountA + amountB;
        remainderRay = remainderA + remainderB;
        if (remainderRay >= RAY) {
            ++amount;
            remainderRay -= RAY;
        }
    }
}
