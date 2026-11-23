// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

/// @notice The Statics Diamond maintains this state through the Genesis activation registry callback.
interface IGenesisTransitionSource {
    function genesisCollection() external view returns (address);
    function genesisRecoveryVault() external view returns (address);
    function genesisTransferTrackingStartedAt() external view returns (uint64);
    function genesisTransferState(uint256 operatorId) external view returns (uint64 nonce, uint64 lastTransferAt);
    function genesisOperatorFeeRouter() external view returns (address);
}

interface IOperatorTransitionReceiver {
    function onOperatorTransition(
        uint256 operatorId,
        address previousOwner,
        address nextOwner,
        uint16 previousMultiplierBps,
        uint16 nextMultiplierBps,
        uint64 nonce
    ) external returns (bytes4);
}
