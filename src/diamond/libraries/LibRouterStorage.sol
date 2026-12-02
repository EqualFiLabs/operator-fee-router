// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {OperatorAssetState, Registration, RewardBook} from "../shared/RouterTypes.sol";

/// @notice ERC-7201 namespaced router state shared by every facet.
library LibRouterStorage {
    /// @dev keccak256(abi.encode(uint256(keccak256("equalfi.operatorFeeRouter.router")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant ROUTER_STORAGE_SLOT = 0x40a4f16d99aed578c2c313961f65c4f3ac0aeec5c2f4ba31cef365f98ab0f000;

    /// @custom:storage-location erc7201:equalfi.operatorFeeRouter.router
    struct Layout {
        address operatorCollection;
        address activationRegistry;
        address operatorVault;
        address staticsDiamond;
        uint64 maturityDelay;
        bool initialized;
        uint256 reentrancyStatus;
        uint256 totalWeight;
        address[] rewardAssets;
        mapping(address asset => RewardBook book) books;
        mapping(address asset => bool deregistered) deregistered;
        mapping(address asset => uint256 amount) expired;
        mapping(uint256 operatorId => Registration registration) registrations;
        mapping(uint256 operatorId => mapping(address asset => OperatorAssetState state)) operatorAssets;
        // Append-only below this line.
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 slot = ROUTER_STORAGE_SLOT;
        assembly ("memory-safe") {
            l.slot := slot
        }
    }
}
