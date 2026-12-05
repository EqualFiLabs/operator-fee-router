// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {Script} from "forge-std/Script.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {DiamondCutFacet} from "../src/diamond/facets/DiamondCutFacet.sol";
import {DiamondLoupeFacet} from "../src/diamond/facets/DiamondLoupeFacet.sol";
import {GenesisFacet} from "../src/diamond/facets/GenesisFacet.sol";
import {GovernanceFacet} from "../src/diamond/facets/GovernanceFacet.sol";
import {OperatorFacet} from "../src/diamond/facets/OperatorFacet.sol";
import {RewardAssetFacet} from "../src/diamond/facets/RewardAssetFacet.sol";
import {RewardDepositFacet} from "../src/diamond/facets/RewardDepositFacet.sol";
import {RouterViewFacet} from "../src/diamond/facets/RouterViewFacet.sol";
import {OperatorFeeRouterInit} from "../src/diamond/init/OperatorFeeRouterInit.sol";
import {IOperatorFeeRouterDiamond} from "../src/diamond/interfaces/IOperatorFeeRouterDiamond.sol";
import {RouterSelectors} from "../src/diamond/libraries/RouterSelectors.sol";
import {OperatorFeeRouterDiamond} from "../src/diamond/OperatorFeeRouterDiamond.sol";
import {FacetCut, FacetCutAction} from "../src/diamond/shared/RouterTypes.sol";

/// @notice Deploys the Operator Fee Router Diamond on Robinhood Chain with the existing router timelock as authority.
/// @dev Every facet and the initializer are deployed in one broadcast; the Diamond constructor installs them and runs
/// the initializer, so the deployer never holds configuration power.
contract DeployOperatorFeeRouterDiamond is Script {
    uint256 internal constant ROBINHOOD_CHAIN_ID = 4_663;
    address internal constant OPERATOR_COLLECTION = 0xad5E9F96A91D1A6F550580b157af2068A0e8F0BE;
    address internal constant ACTIVATION_REGISTRY = 0xfC62e99CaE93878f83801f3d6Bb4f1762E720B30;
    address internal constant OPERATOR_VAULT = 0x8AAAF9a22f439589987B8f1e69d79ca4f648C297;
    /// @dev The deployed Statics fee receiver and Genesis treasury; see the Statics Genesis deployment manifest.
    address internal constant FEE_RECEIVER = 0x4aa7237527A120c5aFD8Eb89718b57DaB3EDb6cc;
    address internal constant TREASURY = 0x0Ce4140f3Ab03024623a75F248D467912C7E1725;
    /// @dev The launch distributor's live Operator share of fee-receiver revenue.
    uint16 internal constant GENESIS_REWARD_SHARE_BPS = 4_000;
    /// @dev The 24-hour router timelock deployed with V1; see deployments/4663/operator-fee-router.json.
    address internal constant ROUTER_TIMELOCK = 0x94829084Fca41ECE4648D328caEfc813a4Bc8A5b;
    bytes32 internal constant ROUTER_TIMELOCK_CODEHASH =
        0x847fa23e187cdd077cbcff23a931d8db08474cdde998838feaf69c2f3a722b28;
    uint256 internal constant ROUTER_TIMELOCK_DELAY = 24 hours;

    struct Dependencies {
        address operatorCollection;
        address activationRegistry;
        address operatorVault;
        address feeReceiver;
        address treasury;
        uint16 genesisRewardShareBps;
        address authority;
    }

    struct Deployment {
        IOperatorFeeRouterDiamond diamond;
        address init;
        address[8] facets;
    }

    error WrongChain(uint256 actual);
    error ZeroAddress();
    error UnexpectedAuthority(address authority, bytes32 codehash, uint256 delay);
    error DeploymentMismatch(string check);

    string[8] internal facetNames = [
        "DiamondCutFacet",
        "DiamondLoupeFacet",
        "GovernanceFacet",
        "RewardAssetFacet",
        "RewardDepositFacet",
        "OperatorFacet",
        "RouterViewFacet",
        "GenesisFacet"
    ];

    function run() external returns (Deployment memory deployment) {
        if (block.chainid != ROBINHOOD_CHAIN_ID) revert WrongChain(block.chainid);
        address deployer = _deployer();
        if (deployer == address(0)) revert ZeroAddress();

        Dependencies memory dependencies = _dependencies();
        _checkAuthority(dependencies.authority);

        vm.startBroadcast(deployer);
        deployment = _deploy(dependencies);
        vm.stopBroadcast();

        _verify(deployment, dependencies);
        _writeCandidate(deployment, dependencies);
    }

    function _deployer() internal view virtual returns (address) {
        return vm.envAddress("OPERATOR_ROUTER_DEPLOYER");
    }

    function _dependencies() internal view virtual returns (Dependencies memory) {
        return Dependencies(
            OPERATOR_COLLECTION,
            ACTIVATION_REGISTRY,
            OPERATOR_VAULT,
            FEE_RECEIVER,
            TREASURY,
            GENESIS_REWARD_SHARE_BPS,
            ROUTER_TIMELOCK
        );
    }

    function _checkAuthority(address authority) internal view virtual {
        uint256 delay = TimelockController(payable(authority)).getMinDelay();
        if (authority.codehash != ROUTER_TIMELOCK_CODEHASH || delay != ROUTER_TIMELOCK_DELAY) {
            revert UnexpectedAuthority(authority, authority.codehash, delay);
        }
    }

    function _deploy(Dependencies memory dependencies) internal returns (Deployment memory deployment) {
        deployment.facets[0] = address(new DiamondCutFacet());
        deployment.facets[1] = address(new DiamondLoupeFacet());
        deployment.facets[2] = address(new GovernanceFacet());
        deployment.facets[3] = address(new RewardAssetFacet());
        deployment.facets[4] = address(new RewardDepositFacet());
        deployment.facets[5] = address(new OperatorFacet());
        deployment.facets[6] = address(new RouterViewFacet());
        deployment.facets[7] = address(new GenesisFacet());
        deployment.init = address(new OperatorFeeRouterInit());
        deployment.diamond = IOperatorFeeRouterDiamond(
            address(
                new OperatorFeeRouterDiamond(
                    dependencies.authority, cuts(deployment.facets), deployment.init, initCalldata(dependencies)
                )
            )
        );
    }

    function cuts(address[8] memory facets) public pure returns (FacetCut[] memory result) {
        bytes4[][8] memory selectors = facetSelectors();
        result = new FacetCut[](8);
        for (uint256 i; i < 8; ++i) {
            result[i] = FacetCut(facets[i], FacetCutAction.Add, selectors[i]);
        }
    }

    function facetSelectors() public pure returns (bytes4[][8] memory selectors) {
        selectors[0] = RouterSelectors.diamondCut();
        selectors[1] = RouterSelectors.diamondLoupe();
        selectors[2] = RouterSelectors.governance();
        selectors[3] = RouterSelectors.rewardAssets();
        selectors[4] = RouterSelectors.rewardDeposits();
        selectors[5] = RouterSelectors.operators();
        selectors[6] = RouterSelectors.views();
        selectors[7] = RouterSelectors.genesis();
    }

    function initCalldata(Dependencies memory dependencies) public pure returns (bytes memory) {
        return abi.encodeCall(
            OperatorFeeRouterInit.initialize,
            (OperatorFeeRouterInit.InitParams(
                    dependencies.operatorCollection,
                    dependencies.feeReceiver,
                    dependencies.treasury,
                    dependencies.genesisRewardShareBps
                ))
        );
    }

    /// @dev Reads the deployment back through the Diamond before any evidence is written.
    function _verify(Deployment memory deployment, Dependencies memory dependencies) internal view {
        IOperatorFeeRouterDiamond diamond = deployment.diamond;
        bytes4[][8] memory selectors = facetSelectors();
        if (diamond.facetAddresses().length != 8) revert DeploymentMismatch("facet count");
        for (uint256 i; i < 8; ++i) {
            bytes4[] memory installed = diamond.facetFunctionSelectors(deployment.facets[i]);
            if (keccak256(abi.encode(installed)) != keccak256(abi.encode(selectors[i]))) {
                revert DeploymentMismatch(facetNames[i]);
            }
        }
        if (diamond.authority() != dependencies.authority) revert DeploymentMismatch("authority");
        if (diamond.pendingAuthority() != address(0)) revert DeploymentMismatch("pending authority");
        if (diamond.finalized()) revert DeploymentMismatch("finalized");
        if (diamond.maturityDelay() != 6 hours) revert DeploymentMismatch("maturity delay");
        if (diamond.operatorCollection() != dependencies.operatorCollection) revert DeploymentMismatch("collection");
        if (diamond.activationRegistry() != dependencies.activationRegistry) revert DeploymentMismatch("registry");
        if (diamond.operatorVault() != dependencies.operatorVault) revert DeploymentMismatch("vault");
        if (diamond.feeReceiver() != dependencies.feeReceiver) revert DeploymentMismatch("fee receiver");
        if (diamond.genesisTreasury() != dependencies.treasury) revert DeploymentMismatch("treasury");
        if (diamond.genesisRewardShareBps() != dependencies.genesisRewardShareBps) revert DeploymentMismatch("share");
        if (diamond.rewardAssetCount() != 0 || diamond.totalEffectiveWeight() != 0) revert DeploymentMismatch("empty");
        // Tracking starts only when the registry's consumer handoff completes.
    }

    function _writeCandidate(Deployment memory deployment, Dependencies memory dependencies) internal virtual {
        string memory root = "operatorFeeRouterDiamond";
        bytes4[][8] memory selectors = facetSelectors();
        string memory facetsJson;
        for (uint256 i; i < 8; ++i) {
            string memory key = facetNames[i];
            vm.serializeAddress(key, "address", deployment.facets[i]);
            vm.serializeBytes32(key, "codehash", deployment.facets[i].codehash);
            facetsJson = vm.serializeString("facets", key, vm.serializeString(key, "selectors", _hex(selectors[i])));
        }
        // The block comes from the mined receipt when the final manifest is written, never from the simulation.
        vm.serializeUint(root, "chainId", block.chainid);
        vm.serializeAddress(root, "diamond", address(deployment.diamond));
        vm.serializeBytes32(root, "diamondCodehash", address(deployment.diamond).codehash);
        vm.serializeAddress(root, "init", deployment.init);
        vm.serializeBytes32(root, "initCodehash", deployment.init.codehash);
        vm.serializeAddress(root, "authority", dependencies.authority);
        vm.serializeAddress(root, "operatorCollection", dependencies.operatorCollection);
        vm.serializeAddress(root, "activationRegistry", dependencies.activationRegistry);
        vm.serializeAddress(root, "operatorVault", dependencies.operatorVault);
        vm.serializeAddress(root, "feeReceiver", dependencies.feeReceiver);
        vm.serializeAddress(root, "treasury", dependencies.treasury);
        vm.serializeUint(root, "genesisRewardShareBps", dependencies.genesisRewardShareBps);
        string memory json = vm.serializeString(root, "facets", facetsJson);
        vm.writeJson(
            json, string.concat(vm.projectRoot(), "/deployments/4663/operator-fee-router-diamond.candidate.json")
        );
    }

    function _hex(bytes4[] memory selectors) private pure returns (string[] memory values) {
        values = new string[](selectors.length);
        for (uint256 i; i < selectors.length; ++i) {
            values[i] = vm.toString(abi.encodePacked(selectors[i]));
        }
    }
}
