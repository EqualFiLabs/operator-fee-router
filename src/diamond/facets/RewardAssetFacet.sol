// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {IRewardAssets} from "../interfaces/IRewardAssets.sol";
import {LibExactTransfer} from "../libraries/LibExactTransfer.sol";
import {LibRewards} from "../libraries/LibRewards.sol";
import {LibRouterStorage} from "../libraries/LibRouterStorage.sol";
import {RewardBook, RouterConstants} from "../shared/RouterTypes.sol";
import {RouterModifiers} from "./RouterModifiers.sol";

/// @notice Reward-asset lifecycle: registration, deposit switches, claim-only expiry and surplus recovery.
contract RewardAssetFacet is IRewardAssets, RouterModifiers {
    function registerRewardAsset(address asset) external nonReentrant onlyAssetManager {
        LibRouterStorage.Layout storage l = LibRouterStorage.layout();
        if (l.deregistered[asset]) revert RewardAssetPermanentlyDeregistered(asset);
        _requireContract(asset);
        RewardBook storage book = l.books[asset];
        if (book.registered) revert RewardAssetAlreadyRegistered(asset);
        if (l.rewardAssets.length == RouterConstants.MAX_REWARD_ASSETS) revert RewardAssetLimitReached();
        uint8 decimals = IERC20Metadata(asset).decimals();
        if (decimals > RouterConstants.MAX_REWARD_ASSET_DECIMALS) {
            revert UnsupportedRewardAssetDecimals(asset, decimals);
        }

        book.registered = true;
        book.depositsEnabled = true;
        l.rewardAssets.push(asset);
        emit RewardAssetRegistered(asset);
        emit RewardAssetEnabled(asset, true);
    }

    function setRewardAssetEnabled(address asset, bool enabled) external onlyAssetManager {
        RewardBook storage book = LibRewards.registeredBook(LibRouterStorage.layout(), asset);
        if (book.depositsEnabled == enabled) return;
        book.depositsEnabled = enabled;
        emit RewardAssetEnabled(asset, enabled);
    }

    /// @notice Expires every unclaimed entitlement of a claim-only asset and frees its slot permanently.
    /// @dev Makes no token call, so a broken token cannot block expiry.
    function deregisterRewardAsset(address asset) external nonReentrant onlyAuthority {
        LibRouterStorage.Layout storage l = LibRouterStorage.layout();
        RewardBook storage book = LibRewards.registeredBook(l, asset);
        if (book.depositsEnabled) revert RewardAssetNotClaimOnly(asset);

        uint256 expiredAmount = book.liability;
        l.expired[asset] = expiredAmount;
        book.liability = 0;
        book.heldForfeiture = 0;
        book.heldForfeitureRemainderRay = 0;
        book.registered = false;
        l.deregistered[asset] = true;

        address[] storage assets = l.rewardAssets;
        uint256 assetCount = assets.length;
        for (uint256 i; i < assetCount; ++i) {
            if (assets[i] == asset) {
                assets[i] = assets[assetCount - 1];
                assets.pop();
                break;
            }
        }
        emit RewardAssetDeregistered(asset, expiredAmount);
    }

    function recoverSurplus(address asset, address receiver, uint256 amount) external nonReentrant onlyAuthority {
        _requireContract(asset);
        if (receiver == address(0) || receiver == address(this)) revert InvalidReceiver(receiver);
        if (amount == 0) revert ZeroAmount();
        uint256 surplus = _availableSurplus(asset);
        if (amount > surplus) revert InsufficientSurplus(asset, amount, surplus);
        LibExactTransfer.pushExact(asset, receiver, amount);
        emit SurplusRecovered(asset, receiver, amount);
    }

    function isRewardAsset(address asset) external view returns (bool) {
        return LibRouterStorage.layout().books[asset].registered;
    }

    function rewardAssetEnabled(address asset) external view returns (bool) {
        return LibRouterStorage.layout().books[asset].depositsEnabled;
    }

    function isRewardAssetDeregistered(address asset) external view returns (bool) {
        return LibRouterStorage.layout().deregistered[asset];
    }

    function expiredRewards(address asset) external view returns (uint256) {
        return LibRouterStorage.layout().expired[asset];
    }

    function rewardAssetCount() external view returns (uint256) {
        return LibRouterStorage.layout().rewardAssets.length;
    }

    function rewardAssetAt(uint256 index) external view returns (address) {
        return LibRouterStorage.layout().rewardAssets[index];
    }

    function rewardAssets() external view returns (address[] memory) {
        return LibRouterStorage.layout().rewardAssets;
    }

    function rewardBook(address asset) external view returns (RewardBook memory) {
        return LibRouterStorage.layout().books[asset];
    }

    function heldForfeiture(address asset) external view returns (uint256 amount, uint256 remainderRay) {
        RewardBook storage book = LibRouterStorage.layout().books[asset];
        return (book.heldForfeiture, book.heldForfeitureRemainderRay);
    }

    function availableSurplus(address asset) external view returns (uint256) {
        return _availableSurplus(asset);
    }

    function _availableSurplus(address asset) private view returns (uint256) {
        uint256 balance = IERC20(asset).balanceOf(address(this));
        uint256 liability = LibRouterStorage.layout().books[asset].liability;
        return balance > liability ? balance - liability : 0;
    }

    function _requireContract(address account) private view {
        if (account == address(0)) revert ZeroAddress();
        if (account.code.length == 0) revert AddressHasNoCode(account);
    }
}
