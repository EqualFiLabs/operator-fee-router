// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

/// @notice Statics Diamond views the router reads. The router is never called by Statics.
interface IStaticsTransferSource {
    function genesisTransferState(uint256 genesisId) external view returns (uint64 nonce, uint64 lastTransferAt);
    function genesisTransferTrackingStartedAt() external view returns (uint64);
    function genesisCollection() external view returns (address);
    function genesisRecoveryVault() external view returns (address);
}
