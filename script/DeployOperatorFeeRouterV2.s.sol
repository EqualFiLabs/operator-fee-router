// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {Script} from "forge-std/Script.sol";
import {OperatorFeeRouterV2} from "../src/OperatorFeeRouterV2.sol";
import {OperatorFeeRouterTimelock} from "../src/OperatorFeeRouterTimelock.sol";

/// @notice Deploys only V2, using the recorded Router timelock. Binding and bootstrap occur
/// after source verification as separate operations.
contract DeployOperatorFeeRouterV2 is Script {
    uint256 private constant ROBINHOOD_CHAIN_ID = 4_663;
    string private constant DEPLOYMENT_RECORD = "/deployments/4663/operator-fee-router.json";

    error WrongChain(uint256 actual);
    error InvalidDeploymentSigner();
    error InvalidRecordedGovernance();

    function run() external returns (OperatorFeeRouterV2 router) {
        if (block.chainid != ROBINHOOD_CHAIN_ID) revert WrongChain(block.chainid);
        address deployer = vm.envAddress("OPERATOR_ROUTER_DEPLOYER");
        if (deployer == address(0)) revert InvalidDeploymentSigner();
        address diamond = vm.envAddress("OPERATOR_ROUTER_GENESIS_DIAMOND");
        string memory record = vm.readFile(string.concat(vm.projectRoot(), DEPLOYMENT_RECORD));
        address authority = vm.parseJsonAddress(record, ".timelock");
        OperatorFeeRouterTimelock timelock = OperatorFeeRouterTimelock(payable(authority));
        if (
            authority.codehash != vm.parseJsonBytes32(record, ".timelockCodehash")
                || timelock.getMinDelay() < timelock.MIN_DELAY()
                || !timelock.hasRole(timelock.PROPOSER_ROLE(), vm.parseJsonAddress(record, ".timelockProposer"))
        ) revert InvalidRecordedGovernance();

        address collection = vm.parseJsonAddress(record, ".operatorCollection");
        address registry = vm.parseJsonAddress(record, ".activationRegistry");
        address vault = vm.parseJsonAddress(record, ".operatorVault");
        vm.broadcast(deployer);
        router = new OperatorFeeRouterV2(collection, registry, vault, authority, diamond);
    }
}
