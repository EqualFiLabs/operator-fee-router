// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";

import {TestnetRouterAdmin} from "../src/testnet/TestnetRouterAdmin.sol";

contract RouterAdminTarget {
    address public lastAsset;
    bool public lastEnabled;

    function registerRewardAsset(address asset) external {
        lastAsset = asset;
        lastEnabled = true;
    }

    function setRewardAssetEnabled(address asset, bool enabled) external {
        lastAsset = asset;
        lastEnabled = enabled;
    }
}

contract TestnetRouterAdminTest is Test {
    address internal constant PINNED_OWNER = 0x6Ae2aD9905FEDC8270b828294D4b9CEC7CBBE316;
    bytes32 internal constant PINNED_RUNTIME_HASH = 0xf8241288f0fbf124a70d0247b3a11b2cc183400bdb5a5a181b2ce2517e23cc05;

    address internal owner = makeAddr("owner");
    address internal outsider = makeAddr("outsider");
    address internal asset = makeAddr("asset");

    TestnetRouterAdmin internal admin;
    RouterAdminTarget internal target;

    function setUp() public {
        vm.chainId(46_630);
        admin = new TestnetRouterAdmin(owner);
        target = new RouterAdminTarget();
    }

    function test_ReproducesPinnedRuntimeHash() public {
        TestnetRouterAdmin pinned = new TestnetRouterAdmin(PINNED_OWNER);
        assertEq(keccak256(_withPinnedMetadataTrailer(address(pinned).code)), PINNED_RUNTIME_HASH);
    }

    /// @dev The pinned artifact was built without an embedded metadata hash. Compiler output before the CBOR trailer
    /// does not depend on that setting, so replace the current trailer with the version-only trailer it carried.
    function _withPinnedMetadataTrailer(bytes memory code) private pure returns (bytes memory) {
        uint256 trailerLength = ((uint256(uint8(code[code.length - 2])) << 8) | uint8(code[code.length - 1])) + 2;
        bytes memory body = new bytes(code.length - trailerLength);
        for (uint256 i; i < body.length; ++i) {
            body[i] = code[i];
        }
        return bytes.concat(body, hex"a164736f6c6343000826000a");
    }

    function test_BindsOneRouterAndForwardsOnlyForOwner() public {
        vm.prank(owner);
        admin.bindRouter(address(target));
        assertEq(admin.router(), address(target));

        vm.prank(owner);
        admin.registerRewardAsset(asset);
        assertEq(target.lastAsset(), asset);
        assertTrue(target.lastEnabled());

        vm.prank(owner);
        admin.setRewardAssetEnabled(asset, false);
        assertFalse(target.lastEnabled());

        vm.expectRevert(TestnetRouterAdmin.AlreadyBound.selector);
        vm.prank(owner);
        admin.bindRouter(address(target));

        vm.expectRevert(abi.encodeWithSelector(TestnetRouterAdmin.NotOwner.selector, outsider));
        vm.prank(outsider);
        admin.registerRewardAsset(asset);
    }

    function test_RejectsUnauthorizedBindingAndForwarding() public {
        vm.expectRevert(abi.encodeWithSelector(TestnetRouterAdmin.NotOwner.selector, outsider));
        vm.prank(outsider);
        admin.bindRouter(address(target));

        vm.expectRevert(abi.encodeWithSelector(TestnetRouterAdmin.NotOwner.selector, outsider));
        vm.prank(outsider);
        admin.setRewardAssetEnabled(asset, true);
    }

    function test_RejectsWrongChainAndInvalidAddresses() public {
        vm.expectRevert(TestnetRouterAdmin.InvalidAddress.selector);
        new TestnetRouterAdmin(address(0));

        vm.expectRevert(TestnetRouterAdmin.InvalidAddress.selector);
        vm.prank(owner);
        admin.bindRouter(address(0));

        vm.expectRevert(TestnetRouterAdmin.InvalidAddress.selector);
        vm.prank(owner);
        admin.registerRewardAsset(asset);

        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(TestnetRouterAdmin.WrongChain.selector, 1));
        new TestnetRouterAdmin(owner);
    }
}
