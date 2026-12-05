// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

/// @notice Activation registry views the router reads.
interface IActivationRegistryReader {
    function genesisCollection() external view returns (address);
    function multiplierBps(uint256 genesisId) external view returns (uint16);
    function activeConsumer() external view returns (address);
}
