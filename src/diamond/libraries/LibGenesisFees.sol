// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IGenesisFeeReceiver} from "../interfaces/IGenesisExternal.sol";
import {IRouterErrors} from "../interfaces/IRouterErrors.sol";
import {IRouterEvents} from "../interfaces/IRouterEvents.sol";
import {RewardBook, RouterConstants} from "../shared/RouterTypes.sol";
import {LibExactTransfer} from "./LibExactTransfer.sol";
import {LibRewards} from "./LibRewards.sol";
import {LibRouterStorage} from "./LibRouterStorage.sol";

/// @notice Fee-receiver revenue: harvested and split before Total Weight grows, so a new or upgraded registration
/// never shares in fees that accrued before it.
library LibGenesisFees {
    /// @notice Harvests the canonical pool's fees, then claims and splits this router's STATICS and numeraire
    /// attribution. A failing fee source is skipped so it cannot block registrations; attributed fees still settle.
    function collect(LibRouterStorage.Layout storage l)
        internal
        returns (uint256 staticsAmount, uint256 numeraireAmount)
    {
        IGenesisFeeReceiver receiver = IGenesisFeeReceiver(l.feeReceiver);
        if (receiver.activeDistributor() == address(this)) {
            try receiver.harvest() {} catch {}
        }
        staticsAmount = _collect(l, receiver, l.statics);
        numeraireAmount = _collect(l, receiver, l.numeraire);
    }

    function _collect(LibRouterStorage.Layout storage l, IGenesisFeeReceiver receiver, address asset)
        private
        returns (uint256 amount)
    {
        amount = receiver.distributorClaimable(address(this), asset);
        if (amount == 0) return 0;
        uint256 balanceBefore = IERC20(asset).balanceOf(address(this));
        uint256 reported = receiver.claimDistributorFees(asset, address(this));
        uint256 received = IERC20(asset).balanceOf(address(this)) - balanceBefore;
        if (reported != amount || received != amount) {
            revert IRouterErrors.InexactTokenTransfer(asset, amount, reported, received);
        }

        RewardBook storage book = l.books[asset];
        uint256 operatorAmount;
        // A claim-only asset takes no new value: deregistration would expire it.
        if (book.registered && book.depositsEnabled && l.totalWeight != 0) {
            operatorAmount = Math.mulDiv(amount, l.genesisRewardShareBps, RouterConstants.BPS);
        }
        if (operatorAmount != 0) LibRewards.credit(l, asset, book, operatorAmount);
        uint256 treasuryAmount = amount - operatorAmount;
        if (treasuryAmount != 0) LibExactTransfer.pushExact(asset, l.treasury, treasuryAmount);
        emit IRouterEvents.GenesisFeesHarvested(asset, amount, operatorAmount, treasuryAmount);
    }
}
