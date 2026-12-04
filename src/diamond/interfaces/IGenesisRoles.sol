// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IGenesisRecoveryDistributor} from "./IGenesisExternal.sol";
import {IRouterErrors} from "./IRouterErrors.sol";
import {IRouterEvents} from "./IRouterEvents.sol";

/// @notice The router's roles in the deployed Genesis system: activation-registry consumer, fee-receiver distributor
/// and recovery distributor.
interface IGenesisRoles is IGenesisRecoveryDistributor, IRouterErrors, IRouterEvents {
    function onGenesisTransition(
        uint256 genesisId,
        address previousOwner,
        address nextOwner,
        uint16 previousMultiplierBps,
        uint16 nextMultiplierBps
    ) external;
    function acceptGenesisConsumerRole() external;
    function acceptGenesisDistributorRole() external;
    function harvestGenesisFees() external returns (uint256 staticsAmount, uint256 numeraireAmount);
    function setGenesisRewardShareBps(uint16 shareBps) external;
    function setGenesisTreasury(address treasury) external;
    function genesisTransferState(uint256 genesisId) external view returns (uint64 nonce, uint64 lastTransferAt);
    function genesisTransferTrackingStartedAt() external view returns (uint64);
    function genesisRewardShareBps() external view returns (uint16);
    function genesisTreasury() external view returns (address);
}
