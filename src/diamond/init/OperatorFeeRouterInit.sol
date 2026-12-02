// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IOperatorCollection} from "../../interfaces/IOperatorCollection.sol";
import {IActivationRegistryReader} from "../interfaces/IActivationRegistryReader.sol";
import {IDiamondCut} from "../interfaces/IDiamondCut.sol";
import {IDiamondLoupe} from "../interfaces/IDiamondLoupe.sol";
import {IRouterErrors} from "../interfaces/IRouterErrors.sol";
import {IRouterEvents} from "../interfaces/IRouterEvents.sol";
import {IStaticsTransferSource} from "../interfaces/IStaticsTransferSource.sol";
import {LibDiamond} from "../libraries/LibDiamond.sol";
import {LibGuard} from "../libraries/LibGuard.sol";
import {LibRouterStorage} from "../libraries/LibRouterStorage.sol";
import {RouterConstants} from "../shared/RouterTypes.sol";

/// @notice One-time initializer, delegatecalled by the Diamond constructor.
contract OperatorFeeRouterInit is IRouterErrors, IRouterEvents {
    struct InitParams {
        address operatorCollection;
        address activationRegistry;
        address operatorVault;
        address staticsDiamond;
    }

    function initialize(InitParams calldata params) external {
        LibRouterStorage.Layout storage l = LibRouterStorage.layout();
        if (l.initialized) revert AlreadyInitialized();

        _requireContract(params.operatorCollection);
        _requireContract(params.activationRegistry);
        _requireContract(params.operatorVault);
        _requireContract(params.staticsDiamond);

        IOperatorCollection collection = IOperatorCollection(params.operatorCollection);
        uint256 collectionSize = collection.COLLECTION_SIZE();
        if (collectionSize != RouterConstants.COLLECTION_SIZE) revert InvalidCollectionSize(collectionSize);
        address configured = collection.vault();
        if (configured != params.operatorVault) revert InvalidCollectionVault(params.operatorVault, configured);
        configured = collection.activationRegistry();
        if (configured != params.activationRegistry) {
            revert InvalidCollectionRegistry(params.activationRegistry, configured);
        }
        configured = IActivationRegistryReader(params.activationRegistry).genesisCollection();
        if (configured != params.operatorCollection) {
            revert InvalidRegistryCollection(params.operatorCollection, configured);
        }
        IStaticsTransferSource statics = IStaticsTransferSource(params.staticsDiamond);
        configured = statics.genesisCollection();
        if (configured != params.operatorCollection) {
            revert InvalidStaticsCollection(params.operatorCollection, configured);
        }
        configured = statics.genesisRecoveryVault();
        if (configured != params.operatorVault) revert InvalidStaticsVault(params.operatorVault, configured);

        l.operatorCollection = params.operatorCollection;
        l.activationRegistry = params.activationRegistry;
        l.operatorVault = params.operatorVault;
        l.staticsDiamond = params.staticsDiamond;
        l.maturityDelay = RouterConstants.DEFAULT_MATURITY_DELAY;
        l.reentrancyStatus = LibGuard.NOT_ENTERED;
        l.initialized = true;

        LibDiamond.DiamondStorage storage ds = LibDiamond.diamondStorage();
        ds.supportedInterfaces[type(IERC165).interfaceId] = true;
        ds.supportedInterfaces[type(IDiamondCut).interfaceId] = true;
        ds.supportedInterfaces[type(IDiamondLoupe).interfaceId] = true;

        emit RouterInitialized(
            params.operatorCollection,
            params.activationRegistry,
            params.operatorVault,
            params.staticsDiamond,
            RouterConstants.DEFAULT_MATURITY_DELAY
        );
    }

    function _requireContract(address account) private view {
        if (account == address(0)) revert ZeroAddress();
        if (account.code.length == 0) revert AddressHasNoCode(account);
    }
}
