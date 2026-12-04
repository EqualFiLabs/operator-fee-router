// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {DiamondCutFacet} from "../../src/diamond/facets/DiamondCutFacet.sol";
import {DiamondLoupeFacet} from "../../src/diamond/facets/DiamondLoupeFacet.sol";
import {GenesisFacet} from "../../src/diamond/facets/GenesisFacet.sol";
import {GovernanceFacet} from "../../src/diamond/facets/GovernanceFacet.sol";
import {OperatorFacet} from "../../src/diamond/facets/OperatorFacet.sol";
import {RewardAssetFacet} from "../../src/diamond/facets/RewardAssetFacet.sol";
import {RewardDepositFacet} from "../../src/diamond/facets/RewardDepositFacet.sol";
import {RouterViewFacet} from "../../src/diamond/facets/RouterViewFacet.sol";
import {OperatorFeeRouterInit} from "../../src/diamond/init/OperatorFeeRouterInit.sol";
import {IOperatorFeeRouterDiamond} from "../../src/diamond/interfaces/IOperatorFeeRouterDiamond.sol";
import {RouterSelectors} from "../../src/diamond/libraries/RouterSelectors.sol";
import {OperatorFeeRouterDiamond} from "../../src/diamond/OperatorFeeRouterDiamond.sol";
import {FacetCut, FacetCutAction, RouterConstants} from "../../src/diamond/shared/RouterTypes.sol";
import {MockERC20} from "../mocks/MockTokens.sol";
import {
    MockActivationRegistry,
    MockFeeReceiver,
    MockGenesisCollection,
    MockGenesisVault,
    MockRoleAuthority
} from "./mocks/MockStaticsSystem.sol";

/// @dev Deploys the Router Diamond against a mock Genesis system, with the router as the registry's consumer.
/// The fee receiver's distributor role is left to the tests that use it.
abstract contract RouterFixture is Test {
    uint256 internal constant RAY = 1e27;
    uint64 internal constant MATURITY = 6 hours;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");
    address internal contributor = makeAddr("contributor");
    address internal receiver = makeAddr("receiver");
    address internal outsider = makeAddr("outsider");
    address internal treasury = makeAddr("treasury");
    uint16 internal constant SHARE_BPS = 4_000;

    MockGenesisVault internal vault;
    MockGenesisCollection internal collection;
    MockActivationRegistry internal registry;
    MockERC20 internal staticsToken;
    MockERC20 internal numeraireToken;
    MockFeeReceiver internal feeReceiver;
    MockRoleAuthority internal authority;
    OperatorFeeRouterInit internal initializer;
    IOperatorFeeRouterDiamond internal router;

    struct Facets {
        address cut;
        address loupe;
        address governance;
        address assets;
        address deposits;
        address operators;
        address views;
        address genesis;
    }

    Facets internal facets;

    function setUp() public virtual {
        vm.warp(1_000_000);
        vault = new MockGenesisVault();
        collection = new MockGenesisCollection(address(vault));
        registry = new MockActivationRegistry(address(collection));
        collection.bindActivationRegistry(address(registry));
        staticsToken = new MockERC20("Statics", "STATICS");
        numeraireToken = new MockERC20("Wrapped Ether", "WETH");
        feeReceiver = new MockFeeReceiver(address(staticsToken), address(numeraireToken));
        authority = new MockRoleAuthority();
        initializer = new OperatorFeeRouterInit();
        router = _deployRouter(address(authority));
        _acceptConsumer();
    }

    function _acceptConsumer() internal {
        registry.proposeConsumer(address(router));
        router.acceptGenesisConsumerRole();
    }

    function _deployFacets() internal returns (Facets memory deployed) {
        deployed.cut = address(new DiamondCutFacet());
        deployed.loupe = address(new DiamondLoupeFacet());
        deployed.governance = address(new GovernanceFacet());
        deployed.assets = address(new RewardAssetFacet());
        deployed.deposits = address(new RewardDepositFacet());
        deployed.operators = address(new OperatorFacet());
        deployed.views = address(new RouterViewFacet());
        deployed.genesis = address(new GenesisFacet());
    }

    function _cuts(Facets memory deployed) internal pure returns (FacetCut[] memory cuts) {
        cuts = new FacetCut[](8);
        cuts[0] = FacetCut(deployed.cut, FacetCutAction.Add, RouterSelectors.diamondCut());
        cuts[1] = FacetCut(deployed.loupe, FacetCutAction.Add, RouterSelectors.diamondLoupe());
        cuts[2] = FacetCut(deployed.governance, FacetCutAction.Add, RouterSelectors.governance());
        cuts[3] = FacetCut(deployed.assets, FacetCutAction.Add, RouterSelectors.rewardAssets());
        cuts[4] = FacetCut(deployed.deposits, FacetCutAction.Add, RouterSelectors.rewardDeposits());
        cuts[5] = FacetCut(deployed.operators, FacetCutAction.Add, RouterSelectors.operators());
        cuts[6] = FacetCut(deployed.views, FacetCutAction.Add, RouterSelectors.views());
        cuts[7] = FacetCut(deployed.genesis, FacetCutAction.Add, RouterSelectors.genesis());
    }

    function _initCalldata(address collection_, address feeReceiver_, address treasury_, uint16 shareBps)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeCall(
            OperatorFeeRouterInit.initialize,
            (OperatorFeeRouterInit.InitParams(collection_, feeReceiver_, treasury_, shareBps))
        );
    }

    function _deployRouter(address authority_) internal returns (IOperatorFeeRouterDiamond deployed) {
        facets = _deployFacets();
        deployed = IOperatorFeeRouterDiamond(
            address(
                new OperatorFeeRouterDiamond(
                    authority_,
                    _cuts(facets),
                    address(initializer),
                    _initCalldata(address(collection), address(feeReceiver), treasury, SHARE_BPS)
                )
            )
        );
    }

    // ---------------------------------------------------------------------
    // Scenario helpers
    // ---------------------------------------------------------------------

    function _newToken() internal returns (MockERC20 token) {
        token = new MockERC20("Reward", "RWD");
        vm.prank(address(authority));
        router.registerRewardAsset(address(token));
    }

    function _give(uint256 id, address owner) internal {
        collection.transfer(id, owner);
    }

    function _mature() internal {
        vm.warp(block.timestamp + MATURITY);
    }

    function _register(uint256 id, address owner) internal {
        vm.prank(owner);
        router.registerOperator(id);
    }

    /// @dev Moves `id` to `owner`, waits out maturity and registers it.
    function _giveAndRegister(uint256 id, address owner) internal {
        _give(id, owner);
        _mature();
        _register(id, owner);
    }

    function _deposit(MockERC20 token, uint256 amount) internal {
        _fund(token, amount);
        vm.prank(contributor);
        router.addRewards(address(token), amount);
    }

    /// @dev Mints and approves without depositing, so a test can expect events from the deposit call alone.
    function _fund(MockERC20 token, uint256 amount) internal {
        token.mint(contributor, amount);
        vm.prank(contributor);
        token.approve(address(router), amount);
    }

    function _claim(uint256 id, MockERC20 token, address owner) internal returns (uint256) {
        vm.prank(owner);
        return router.claimOperatorRewards(id, address(token), owner);
    }

    function _ids(uint256 a) internal pure returns (uint256[] memory ids) {
        ids = new uint256[](1);
        ids[0] = a;
    }

    function _ids(uint256 a, uint256 b) internal pure returns (uint256[] memory ids) {
        ids = new uint256[](2);
        ids[0] = a;
        ids[1] = b;
    }

    function _addresses(address a) internal pure returns (address[] memory values) {
        values = new address[](1);
        values[0] = a;
    }

    function _addresses(address a, address b) internal pure returns (address[] memory values) {
        values = new address[](2);
        values[0] = a;
        values[1] = b;
    }

    function _proposerRole() internal pure returns (bytes32) {
        return RouterConstants.PROPOSER_ROLE;
    }
}
