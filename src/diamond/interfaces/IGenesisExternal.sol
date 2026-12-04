// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

/// @notice The deployed Statics fee receiver, as seen by its active distributor.
interface IGenesisFeeReceiver {
    function statics() external view returns (address);
    function numeraire() external view returns (address);
    function activeDistributor() external view returns (address);
    function pendingDistributor() external view returns (address);
    function harvest() external returns (uint256 staticsAmount, uint256 numeraireAmount);
    function acceptDistributor() external;
    function distributorClaimable(address distributor, address asset) external view returns (uint256);
    function claimDistributorFees(address asset, address receiver) external returns (uint256 amount);
}

/// @notice The deployed activation registry's consumer handoff.
interface IGenesisConsumerRegistry {
    function acceptConsumer() external;
}

/// @notice The recovery-distributor surface the deployed vault and fee receiver call.
interface IGenesisRecoveryDistributor {
    function checkpointGenesisRecovery(uint256 genesisId, address expectedOwner) external;
    function accrueGenesisRecovery(uint256 amount) external;
    function migratePendingGenesisRecovery(address successor) external returns (uint256 amount);
    function acceptPendingGenesisRecovery(uint256 amount) external;
    function genesisRecoveryVault() external view returns (address);
    function genesisRecoveryAsset() external view returns (address);
    function genesisRecoveryReady() external view returns (bool);
    function pendingGenesisRecovery() external view returns (uint256);
}
