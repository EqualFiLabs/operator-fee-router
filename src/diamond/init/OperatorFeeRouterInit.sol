// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IOperatorCollection} from "../../interfaces/IOperatorCollection.sol";
import {IDiamondCut} from "../interfaces/IDiamondCut.sol";
import {IDiamondLoupe} from "../interfaces/IDiamondLoupe.sol";
import {IGenesisFeeReceiver} from "../interfaces/IGenesisExternal.sol";
import {IRouterErrors} from "../interfaces/IRouterErrors.sol";
import {IRouterEvents} from "../interfaces/IRouterEvents.sol";
import {LibDiamond} from "../libraries/LibDiamond.sol";
import {LibGuard} from "../libraries/LibGuard.sol";
import {LibRouterStorage} from "../libraries/LibRouterStorage.sol";
import {RouterConstants} from "../shared/RouterTypes.sol";

/// @notice One-time initializer, delegatecalled by the Diamond constructor.
/// @dev Takes only the collection and the fee receiver and reads every other dependency from them, so the recorded
/// addresses cannot disagree with the deployed Genesis system.
contract OperatorFeeRouterInit is IRouterErrors, IRouterEvents {
    struct InitParams {
        address operatorCollection;
        address feeReceiver;
        address treasury;
        uint16 genesisRewardShareBps;
    }

    function initialize(InitParams calldata params) external {
        LibRouterStorage.Layout storage l = LibRouterStorage.state();
        if (l.initialized) revert AlreadyInitialized();
        if (params.treasury == address(0)) revert ZeroAddress();
        if (params.treasury == address(this)) revert InvalidReceiver(params.treasury);
        if (params.genesisRewardShareBps > RouterConstants.BPS) {
            revert InvalidRewardShare(params.genesisRewardShareBps);
        }

        IOperatorCollection collection = IOperatorCollection(params.operatorCollection);
        IGenesisFeeReceiver receiver = IGenesisFeeReceiver(params.feeReceiver);
        l.operatorCollection = params.operatorCollection;
        l.activationRegistry = collection.activationRegistry();
        l.operatorVault = collection.vault();
        l.feeReceiver = params.feeReceiver;
        l.statics = receiver.statics();
        l.numeraire = receiver.numeraire();
        l.treasury = params.treasury;
        l.genesisRewardShareBps = params.genesisRewardShareBps;
        l.maturityDelay = RouterConstants.DEFAULT_MATURITY_DELAY;
        l.reentrancyStatus = LibGuard.NOT_ENTERED;
        l.initialized = true;

        LibDiamond.DiamondStorage storage ds = LibDiamond.diamondStorage();
        ds.supportedInterfaces[type(IERC165).interfaceId] = true;
        ds.supportedInterfaces[type(IDiamondCut).interfaceId] = true;
        ds.supportedInterfaces[type(IDiamondLoupe).interfaceId] = true;

        emit RouterInitialized(
            params.operatorCollection,
            l.activationRegistry,
            l.operatorVault,
            params.feeReceiver,
            params.treasury,
            params.genesisRewardShareBps,
            RouterConstants.DEFAULT_MATURITY_DELAY
        );
    }
}
