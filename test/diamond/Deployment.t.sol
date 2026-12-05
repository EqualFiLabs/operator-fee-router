// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {DeployOperatorFeeRouterDiamond} from "../../script/DeployOperatorFeeRouterDiamond.s.sol";
import {OperatorFeeRouterTimelock} from "../../src/OperatorFeeRouterTimelock.sol";
import {RouterFixture} from "./Fixture.sol";

/// @dev Points the script at the fixture's mock Statics system and keeps it from writing deployment evidence. The
/// deployer is set directly: the process environment is shared with test suites running in parallel.
contract DeployDiamondHarness is DeployOperatorFeeRouterDiamond {
    Dependencies internal mocked;
    address internal deployer;
    bool internal skipAuthorityCheck;

    function setMocks(Dependencies memory dependencies, address deployer_) external {
        mocked = dependencies;
        deployer = deployer_;
        skipAuthorityCheck = true;
    }

    function checkAuthority(address authority) external view {
        _checkAuthority(authority);
    }

    function _deployer() internal view override returns (address) {
        return deployer;
    }

    function _dependencies() internal view override returns (Dependencies memory) {
        return mocked;
    }

    function _checkAuthority(address authority) internal view override {
        if (!skipAuthorityCheck) super._checkAuthority(authority);
    }

    function _writeCandidate(Deployment memory, Dependencies memory) internal override {}
}

contract DeploymentTest is RouterFixture {
    address internal constant MAINNET_ROUTER_TIMELOCK = 0x94829084Fca41ECE4648D328caEfc813a4Bc8A5b;

    DeployDiamondHarness internal script;
    address internal deployer = makeAddr("deployer");

    function setUp() public override {
        super.setUp();
        script = new DeployDiamondHarness();
        script.setMocks(
            DeployOperatorFeeRouterDiamond.Dependencies(
                address(collection), address(registry), address(vault), address(statics), address(authority)
            ),
            deployer
        );
    }

    function test_DeploysVerifiedDiamondFromDeployerWithoutPower() public {
        vm.chainId(4_663);
        DeployOperatorFeeRouterDiamond.Deployment memory deployment = script.run();
        assertEq(deployment.diamond.authority(), address(authority));
        assertEq(deployment.diamond.facetAddresses().length, 7);
        assertEq(deployment.diamond.staticsDiamond(), address(statics));
        bytes4[][7] memory selectors = script.facetSelectors();
        for (uint256 i; i < 7; ++i) {
            assertEq(
                abi.encode(deployment.diamond.facetFunctionSelectors(deployment.facets[i])), abi.encode(selectors[i])
            );
        }
        vm.expectRevert();
        vm.prank(deployer);
        deployment.diamond.finalize();
    }

    function test_RejectsADeploymentThatCannotRegister() public {
        vm.chainId(4_663);
        registry.setActiveConsumer(address(0));
        vm.expectRevert(
            abi.encodeWithSelector(DeployOperatorFeeRouterDiamond.DeploymentMismatch.selector, "transfer tracking")
        );
        script.run();
    }

    function test_RejectsOtherChains() public {
        vm.chainId(46_630);
        vm.expectRevert(abi.encodeWithSelector(DeployOperatorFeeRouterDiamond.WrongChain.selector, 46_630));
        script.run();
    }

    function test_RejectsAnyAuthorityButTheRecordedTimelock() public {
        DeployDiamondHarness strict = new DeployDiamondHarness();
        address[] memory accounts = new address[](1);
        accounts[0] = alice;
        OperatorFeeRouterTimelock local = new OperatorFeeRouterTimelock(accounts, accounts);
        vm.expectRevert();
        strict.checkAuthority(address(local));
        vm.expectRevert();
        strict.checkAuthority(address(authority));
    }

    function test_RecordedTimelockPassesOnMainnetFork() public {
        if (!vm.envExists("ROBINHOOD_MAINNET")) {
            vm.skip(true, "ROBINHOOD_MAINNET is not configured");
            return;
        }
        // Pinned after the timelock's deployment (block 112,820,259).
        vm.createSelectFork(vm.envString("ROBINHOOD_MAINNET"), 128_500_000);
        DeployDiamondHarness strict = new DeployDiamondHarness();
        strict.checkAuthority(MAINNET_ROUTER_TIMELOCK);
    }
}
