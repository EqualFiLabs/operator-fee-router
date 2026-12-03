// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

/// @notice Custom errors raised by every Operator Fee Router Diamond facet.
interface IRouterErrors {
    // Access and lifecycle
    error Unauthorized(address caller);
    error NotPendingAuthority(address caller);
    error NoPendingAuthority();
    error InvalidAuthority(address account);
    error NotFinalized();
    error AlreadyFinalized();
    error CutsDisabled();
    error AlreadyInitialized();
    error Reentrancy();

    // Diamond
    error FunctionNotFound(bytes4 selector);
    error NativeAssetUnsupported();
    error EmptySelectors();
    error InvalidFacetAction(uint8 action);
    error SelectorAlreadyExists(bytes4 selector);
    error SelectorDoesNotExist(bytes4 selector);
    error SelectorUnchanged(bytes4 selector);
    error RemoveFacetMustBeZero(address facet);
    error DiamondCannotBeFacet();
    error LoupeSelectorRequired(bytes4 selector);
    error UnexpectedInitializationData();
    error EmptyInitializationData();
    error InitializationFailed(bytes reason);

    // Initialization
    error ZeroAddress();
    error AddressHasNoCode(address account);
    error InvalidCollectionSize(uint256 actual);
    error InvalidCollectionVault(address expected, address actual);
    error InvalidCollectionRegistry(address expected, address actual);
    error InvalidRegistryCollection(address expected, address actual);
    error InvalidStaticsCollection(address expected, address actual);
    error InvalidStaticsVault(address expected, address actual);

    // Reward assets and deposits
    error RewardAssetAlreadyRegistered(address asset);
    error RewardAssetNotRegistered(address asset);
    error RewardAssetDisabled(address asset);
    error RewardAssetPermanentlyDeregistered(address asset);
    error RewardAssetNotClaimOnly(address asset);
    error RewardAssetLimitReached();
    error UnsupportedRewardAssetDecimals(address asset, uint8 decimals);
    error ZeroAmount();
    error ZeroEffectiveWeight();
    error RewardLiabilityLimitExceeded(address asset, uint256 currentLiability, uint256 amount, uint256 limit);
    error NoHeldForfeiture(address asset);
    error InvalidReceiver(address receiver);
    error InexactTokenTransfer(address asset, uint256 expected, uint256 spent, uint256 received);
    error InsufficientSurplus(address asset, uint256 requested, uint256 available);

    // Operators
    error NotOperatorOwner(uint256 operatorId, address caller, address owner);
    error VaultCannotRegister(uint256 operatorId);
    error TransferTrackingUnavailable();
    error OperatorNotMature(uint256 operatorId, uint256 eligibleAt);
    error AlreadyRegistered(uint256 operatorId);
    error NotRegistered(uint256 operatorId);
    error InvalidMultiplier(uint256 operatorId, uint16 multiplierBps);
    error NoRewards();
    error InvalidBatchSize(uint256 size);
    error InvalidMaturityDelay(uint64 delay);
}
