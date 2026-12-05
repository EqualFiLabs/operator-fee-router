// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {LibDiamond} from "../../src/diamond/libraries/LibDiamond.sol";
import {LibRouterStorage} from "../../src/diamond/libraries/LibRouterStorage.sol";
import {RouterFixture} from "./Fixture.sol";

/// @dev Pins ERC-7201 slots and field offsets so a pre-finalization upgrade cannot silently move state.
contract StorageLayoutTest is RouterFixture {
    function test_NamespaceSlotsFollowErc7201() public pure {
        assertEq(LibDiamond.DIAMOND_STORAGE_SLOT, _erc7201("equalfi.operatorFeeRouter.diamond"));
        assertEq(LibRouterStorage.ROUTER_STORAGE_SLOT, _erc7201("equalfi.operatorFeeRouter.router"));
    }

    function test_RouterFieldOffsets() public {
        bytes32 base = LibRouterStorage.ROUTER_STORAGE_SLOT;
        assertEq(_addressAt(base, 0), address(collection));
        assertEq(_addressAt(base, 1), address(registry));
        assertEq(_addressAt(base, 2), address(vault));

        uint256 packed = uint256(vm.load(address(router), _offset(base, 3)));
        assertEq(address(uint160(packed)), address(feeReceiver));
        assertEq(uint64(packed >> 160), 6 hours);
        assertEq(uint8(packed >> 224), 1, "initialized flag");

        assertEq(uint256(vm.load(address(router), _offset(base, 4))), 1, "reentrancy status");

        _newToken();
        _giveAndRegister(7, alice);
        assertEq(uint256(vm.load(address(router), _offset(base, 5))), 10_000, "total weight");
        assertEq(uint256(vm.load(address(router), _offset(base, 6))), 1, "reward asset count");

        bytes32 registrationSlot = keccak256(abi.encode(uint256(7), uint256(_offset(base, 10))));
        uint256 registration = uint256(vm.load(address(router), registrationSlot));
        assertEq(address(uint160(registration)), alice);
        assertEq(uint64(registration >> 160), 1, "nonce");
        assertEq(uint16(registration >> 224), 10_000, "weight");
    }

    function test_GenesisFieldOffsets() public {
        bytes32 base = LibRouterStorage.ROUTER_STORAGE_SLOT;
        uint256 packed = uint256(vm.load(address(router), _offset(base, 12)));
        assertEq(address(uint160(packed)), treasury);
        assertEq(uint16(packed >> 160), SHARE_BPS, "share");
        uint64 trackingStartedAt = router.genesisTransferTrackingStartedAt();
        assertGt(trackingStartedAt, 0);
        assertEq(uint64(packed >> 176), trackingStartedAt, "tracking start");
        assertEq(_addressAt(base, 13), address(staticsToken));
        assertEq(_addressAt(base, 14), address(numeraireToken));

        vm.warp(block.timestamp + 1 days);
        _give(7, alice);
        bytes32 transferSlot = keccak256(abi.encode(uint256(7), uint256(_offset(base, 15))));
        uint256 record = uint256(vm.load(address(router), transferSlot));
        assertEq(uint64(record), 1, "nonce");
        assertEq(uint64(record >> 64), block.timestamp, "last transfer");
    }

    function test_DiamondFieldOffsets() public {
        bytes32 base = LibDiamond.DIAMOND_STORAGE_SLOT;
        assertEq(_addressAt(base, 4), address(authority));
        vm.startPrank(address(authority));
        router.nominateAuthority(alice);
        router.finalize();
        vm.stopPrank();
        uint256 packed = uint256(vm.load(address(router), _offset(base, 5)));
        assertEq(address(uint160(packed)), alice);
        assertEq(uint8(packed >> 160), 1, "cuts disabled");
    }

    function _erc7201(string memory id) private pure returns (bytes32) {
        return keccak256(abi.encode(uint256(keccak256(bytes(id))) - 1)) & ~bytes32(uint256(0xff));
    }

    function _offset(bytes32 base, uint256 index) private pure returns (bytes32) {
        return bytes32(uint256(base) + index);
    }

    function _addressAt(bytes32 base, uint256 index) private view returns (address) {
        return address(uint160(uint256(vm.load(address(router), _offset(base, index)))));
    }
}
