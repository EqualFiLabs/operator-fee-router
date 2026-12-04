// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    IGenesisConsumerRegistry,
    IGenesisFeeReceiver,
    IGenesisRecoveryDistributor
} from "../interfaces/IGenesisExternal.sol";
import {IGenesisRoles} from "../interfaces/IGenesisRoles.sol";
import {LibExactTransfer} from "../libraries/LibExactTransfer.sol";
import {LibGenesisFees} from "../libraries/LibGenesisFees.sol";
import {LibRewards} from "../libraries/LibRewards.sol";
import {LibRouterStorage} from "../libraries/LibRouterStorage.sol";
import {RewardBook, RouterConstants, TransferState} from "../shared/RouterTypes.sol";
import {RouterModifiers} from "./RouterModifiers.sol";

/// @notice The router's roles in the deployed Genesis system.
/// @dev As the activation registry's consumer it only records owner-changing transfers; it settles nothing, so its
/// cost does not grow with the number of reward assets. As the fee receiver's distributor it splits STATICS and
/// numeraire revenue between registered Operators and the treasury. As the recovery distributor it books the vault's
/// credit-recovery STATICS for registered Operators. The deployed registry, fee receiver and vault enforce who may
/// hand these roles over, so accepting them is open to anyone.
contract GenesisFacet is IGenesisRoles, RouterModifiers {
    // ---------------------------------------------------------------------
    // Activation-registry consumer
    // ---------------------------------------------------------------------

    /// @notice Records an owner-changing transfer. Same-owner activations change nothing here: registrations read the
    /// live multiplier. Not reentrancy-guarded, so an Operator transfer never fails because a router call is open.
    function onGenesisTransition(uint256 genesisId, address previousOwner, address nextOwner, uint16, uint16) external {
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        if (msg.sender != l.activationRegistry) revert Unauthorized(msg.sender);
        if (previousOwner == nextOwner) return;
        TransferState storage record = l.transfers[genesisId];
        uint64 nonce = record.nonce + 1;
        uint64 transferredAt = uint64(block.timestamp);
        record.nonce = nonce;
        record.lastTransferAt = transferredAt;
        emit GenesisTransferObserved(genesisId, nonce, transferredAt);
    }

    /// @notice Completes the registry's consumer handoff that its owner proposed, and starts tracking.
    function acceptGenesisConsumerRole() external {
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        IGenesisConsumerRegistry(l.activationRegistry).acceptConsumer();
        uint64 startedAt = uint64(block.timestamp);
        l.trackingStartedAt = startedAt;
        emit GenesisConsumerAccepted(startedAt);
    }

    function genesisTransferState(uint256 genesisId) external view returns (uint64 nonce, uint64 lastTransferAt) {
        TransferState storage record = LibRouterStorage.state().transfers[genesisId];
        return (record.nonce, record.lastTransferAt);
    }

    function genesisTransferTrackingStartedAt() external view returns (uint64) {
        return LibRouterStorage.state().trackingStartedAt;
    }

    // ---------------------------------------------------------------------
    // Fee distributor
    // ---------------------------------------------------------------------

    /// @notice Completes the fee receiver's distributor handoff that its owner proposed. Not reentrancy-guarded: the
    /// fee receiver migrates the predecessor's pending recovery into `acceptPendingGenesisRecovery` during this call.
    function acceptGenesisDistributorRole() external {
        IGenesisFeeReceiver(LibRouterStorage.state().feeReceiver).acceptDistributor();
        emit GenesisDistributorAccepted();
    }

    /// @notice Harvests the canonical pool's fees and claims this router's STATICS and numeraire attribution. The
    /// Operator share is indexed across registered Weight; the rest, and everything while no Operator is registered,
    /// goes to the treasury.
    function harvestGenesisFees() external nonReentrant returns (uint256 staticsAmount, uint256 numeraireAmount) {
        return LibGenesisFees.collect(LibRouterStorage.state());
    }

    /// @notice Collects first, so fees attributed under the old share are split at the old share.
    function setGenesisRewardShareBps(uint16 shareBps) external nonReentrant onlyAuthority {
        if (shareBps > RouterConstants.BPS) revert InvalidRewardShare(shareBps);
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        LibGenesisFees.collect(l);
        emit GenesisRewardShareUpdated(l.genesisRewardShareBps, shareBps);
        l.genesisRewardShareBps = shareBps;
    }

    function setGenesisTreasury(address treasury) external onlyAuthority {
        if (treasury == address(0) || treasury == address(this)) revert InvalidReceiver(treasury);
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        emit GenesisTreasuryUpdated(l.treasury, treasury);
        l.treasury = treasury;
    }

    function genesisRewardShareBps() external view returns (uint16) {
        return LibRouterStorage.state().genesisRewardShareBps;
    }

    function genesisTreasury() external view returns (address) {
        return LibRouterStorage.state().treasury;
    }

    // ---------------------------------------------------------------------
    // Recovery distributor
    // ---------------------------------------------------------------------

    /// @notice Called by the vault before it takes a defaulted Operator back. Nothing to settle: the transfer bumps
    /// the nonce, and the borrower's registration is forfeited when next touched.
    function checkpointGenesisRecovery(uint256, address) external view {
        if (msg.sender != LibRouterStorage.state().operatorVault) revert Unauthorized(msg.sender);
    }

    /// @notice Books credit-recovery STATICS the vault has already transferred here.
    function accrueGenesisRecovery(uint256 amount) external nonReentrant {
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        if (msg.sender != l.operatorVault) revert Unauthorized(msg.sender);
        _bookRecovery(l, amount);
    }

    /// @notice Receives the outgoing distributor's pending recovery, only while the fee receiver hands the role to
    /// this router: the outgoing distributor is still active and this router is the pending one.
    function acceptPendingGenesisRecovery(uint256 amount) external nonReentrant {
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        IGenesisFeeReceiver receiver = IGenesisFeeReceiver(l.feeReceiver);
        if (
            msg.sender == address(this) || msg.sender != receiver.activeDistributor()
                || receiver.pendingDistributor() != address(this)
        ) {
            revert Unauthorized(msg.sender);
        }
        _bookRecovery(l, amount);
    }

    /// @notice Hands STATICS held for want of registered Weight to a successor distributor. While Operators are
    /// registered, held STATICS is theirs: it is released into the index instead and nothing migrates.
    function migratePendingGenesisRecovery(address successor) external nonReentrant returns (uint256 amount) {
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        if (msg.sender != l.feeReceiver) revert Unauthorized(msg.sender);
        address asset = l.statics;
        RewardBook storage book = l.books[asset];
        if (l.totalWeight != 0) {
            if (book.heldForfeiture != 0 || book.heldForfeitureRemainderRay != 0) {
                LibRewards.distribute(l, asset, book, 0, 0);
            }
            return 0;
        }
        amount = book.heldForfeiture;
        if (amount == 0) return 0;
        book.heldForfeiture = 0;
        book.liability -= amount;
        book.totalClaimed += amount;
        LibExactTransfer.pushExact(asset, successor, amount);
        IGenesisRecoveryDistributor(successor).acceptPendingGenesisRecovery(amount);
        emit PendingGenesisRecoveryMigrated(successor, amount);
    }

    function genesisRecoveryVault() external view returns (address) {
        return LibRouterStorage.state().operatorVault;
    }

    function genesisRecoveryAsset() external view returns (address) {
        return LibRouterStorage.state().statics;
    }

    /// @notice The vault refuses to open or recover credit unless the active distributor reports ready.
    function genesisRecoveryReady() external view returns (bool) {
        return IGenesisFeeReceiver(LibRouterStorage.state().feeReceiver).activeDistributor() == address(this);
    }

    /// @notice STATICS a distributor handoff would migrate: what is held while no Operator is registered.
    function pendingGenesisRecovery() external view returns (uint256) {
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        return l.totalWeight == 0 ? l.books[l.statics].heldForfeiture : 0;
    }

    // ---------------------------------------------------------------------
    // Internals
    // ---------------------------------------------------------------------

    /// @dev Recovery belongs to Operators in full. It is held at zero Weight; it goes to the treasury only if STATICS
    /// is not a registered reward asset taking deposits.
    function _bookRecovery(LibRouterStorage.Layout storage l, uint256 amount) private {
        if (amount == 0) revert ZeroAmount();
        address asset = l.statics;
        RewardBook storage book = l.books[asset];
        uint256 balance = IERC20(asset).balanceOf(address(this));
        uint256 liability = book.liability;
        uint256 available = balance > liability ? balance - liability : 0;
        if (available < amount) revert UnexpectedRecoveryFunds(asset, amount, available);
        uint256 operatorAmount = book.registered && book.depositsEnabled ? amount : 0;
        if (operatorAmount != 0) LibRewards.credit(l, asset, book, operatorAmount);
        uint256 treasuryAmount = amount - operatorAmount;
        if (treasuryAmount != 0) LibExactTransfer.pushExact(asset, l.treasury, treasuryAmount);
        emit GenesisRecoveryAccrued(msg.sender, amount, operatorAmount, treasuryAmount);
    }
}
