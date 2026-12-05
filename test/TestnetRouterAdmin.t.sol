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

    function test_ReproducesPinnedExecutableWithHistoricalTrailer() public {
        TestnetRouterAdmin pinned = new TestnetRouterAdmin(PINNED_OWNER);
        bytes memory runtime = address(pinned).code;
        uint256 size = runtime.length;
        uint256 metadataSize = uint256(uint8(runtime[size - 2])) << 8 | uint8(runtime[size - 1]);
        assertGt(metadataSize, 10, "new build must retain IPFS metadata");
        assertLt(metadataSize + 2, size);
        // The historical 0.8.38 deployment used the compiler-only CBOR trailer.
        // Reconstruct its hash in memory while retaining metadata in the new deployment artifact.
        assembly ("memory-safe") {
            mstore(runtime, sub(size, add(metadataSize, 2)))
        }
        assertEq(keccak256(bytes.concat(runtime, hex"a164736f6c6343000826000a")), PINNED_RUNTIME_HASH);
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
