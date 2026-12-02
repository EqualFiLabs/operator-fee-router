// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRouterGovernance} from "../interfaces/IRouterGovernance.sol";
import {LibDiamond} from "../libraries/LibDiamond.sol";
import {LibRouterStorage} from "../libraries/LibRouterStorage.sol";
import {RouterConstants} from "../shared/RouterTypes.sol";
import {RouterModifiers} from "./RouterModifiers.sol";

/// @notice Two-step authority handover, permanent finalization and Maturity Delay configuration.
contract GovernanceFacet is IRouterGovernance, RouterModifiers {
    function authority() external view returns (address) {
        return LibDiamond.authority();
    }

    function pendingAuthority() external view returns (address) {
        return LibDiamond.diamondStorage().pendingAuthority;
    }

    /// @notice Nomination grants no power; only the nominee can complete the handover.
    function nominateAuthority(address nominee) external onlyAuthority {
        if (nominee == address(0) || nominee == address(this)) revert InvalidAuthority(nominee);
        LibDiamond.diamondStorage().pendingAuthority = nominee;
        emit AuthorityTransferNominated(msg.sender, nominee);
    }

    function cancelAuthorityTransfer() external onlyAuthority {
        LibDiamond.DiamondStorage storage ds = LibDiamond.diamondStorage();
        address nominee = ds.pendingAuthority;
        if (nominee == address(0)) revert NoPendingAuthority();
        ds.pendingAuthority = address(0);
        emit AuthorityTransferCancelled(msg.sender, nominee);
    }

    /// @notice Remains available after finalization; does not touch the cut latch.
    function acceptAuthority() external {
        LibDiamond.DiamondStorage storage ds = LibDiamond.diamondStorage();
        address nominee = ds.pendingAuthority;
        if (nominee == address(0) || msg.sender != nominee) revert NotPendingAuthority(msg.sender);
        address previous = ds.authority;
        ds.authority = nominee;
        ds.pendingAuthority = address(0);
        emit AuthorityTransferred(previous, nominee);
    }

    /// @notice Permanently gives up every remaining configuration power. Only allowed after finalization.
    function renounceAuthority() external onlyAuthority {
        LibDiamond.DiamondStorage storage ds = LibDiamond.diamondStorage();
        if (!ds.cutsDisabled) revert NotFinalized();
        ds.authority = address(0);
        ds.pendingAuthority = address(0);
        emit AuthorityRenounced(msg.sender);
    }

    /// @notice Permanently disables `diamondCut`. Changes nothing else.
    function finalize() external onlyAuthority {
        LibDiamond.disableCuts();
        emit RouterFinalized();
    }

    function finalized() external view returns (bool) {
        return LibDiamond.cutsDisabled();
    }

    /// @notice Applies only to future registrations; existing registrations are unaffected.
    function setMaturityDelay(uint64 delay) external onlyAuthority {
        if (delay < RouterConstants.MIN_MATURITY_DELAY || delay > RouterConstants.MAX_MATURITY_DELAY) {
            revert InvalidMaturityDelay(delay);
        }
        LibRouterStorage.Layout storage l = LibRouterStorage.layout();
        uint64 previous = l.maturityDelay;
        l.maturityDelay = delay;
        emit MaturityDelayUpdated(previous, delay);
    }

    function maturityDelay() external view returns (uint64) {
        return LibRouterStorage.layout().maturityDelay;
    }
}
