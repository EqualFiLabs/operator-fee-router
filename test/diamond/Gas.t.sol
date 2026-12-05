// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {MockERC20} from "../mocks/MockTokens.sol";
import {RouterFixture} from "./Fixture.sol";

/// @dev Cold-storage gas for the per-asset paths. Registration, upgrade and forfeiture scale with the asset count;
/// deposits and transfers do not touch registrations at all.
contract GasTest is RouterFixture {
    /// @dev Budget assumption: Arbitrum-based chains commonly cap a transaction at 32M gas. Keep a full batch well
    /// inside it.
    uint256 internal constant TX_BUDGET = 32_000_000;

    MockERC20[] internal tokens;

    function test_GasAtOneFourAndSixtyFourAssets() public {
        uint256[3] memory counts = [uint256(1), 4, 64];
        for (uint256 c; c < counts.length; ++c) {
            uint256 snapshot = vm.snapshotState();
            _report(counts[c]);
            vm.revertToState(snapshot);
        }
    }

    function test_FullBatchesFitInOneTransactionAtFourAssets() public {
        _assets(4);
        (uint256 registerGas, uint256 forfeitGas) = _fullBatch();
        emit log_named_uint("registerOperators(32) @4 assets", registerGas);
        emit log_named_uint("syncOperators(32 forfeitures) @4 assets", forfeitGas);
        assertLt(registerGas, TX_BUDGET / 2);
        assertLt(forfeitGas, TX_BUDGET / 2);
    }

    /// @dev At the 64-asset cap a keeper sizes batches from these per-Operator costs; no single Operator ever needs
    /// more than a fraction of one transaction.
    function test_WorstSingleOperatorFitsAtSixtyFourAssets() public {
        _assets(64);
        (uint256 registerGas, uint256 forfeitGas) = _fullBatch();
        uint256 batch = router.MAX_OPERATOR_BATCH();
        emit log_named_uint("per-Operator registration @64 assets", registerGas / batch);
        emit log_named_uint("per-Operator forfeiture @64 assets", forfeitGas / batch);

        // Worst case: a new owner registers over a stale registration (forfeit + register) at 64 funded assets.
        _giveAndRegister(200, alice);
        _depositAll();
        collection.transfer(200, bob);
        _mature();
        _cool();
        uint256 before = gasleft();
        _register(200, bob);
        uint256 used = before - gasleft();
        emit log_named_uint("registerOperator over stale @64 assets", used);
        assertLt(used, TX_BUDGET / 4);
    }

    function _fullBatch() private returns (uint256 registerGas, uint256 forfeitGas) {
        _giveAndRegister(100, bob);
        _depositAll();
        uint256 batch = router.MAX_OPERATOR_BATCH();
        uint256[] memory ids = new uint256[](batch);
        for (uint256 i; i < batch; ++i) {
            ids[i] = i + 1;
            _give(i + 1, alice);
        }
        _mature();
        _cool();
        uint256 before = gasleft();
        vm.prank(alice);
        router.registerOperators(ids);
        registerGas = before - gasleft();

        _depositAll();
        for (uint256 i; i < batch; ++i) {
            collection.transfer(i + 1, carol);
        }
        _cool();
        before = gasleft();
        router.syncOperators(ids);
        forfeitGas = before - gasleft();
    }

    function _report(uint256 assetCount) private {
        _assets(assetCount);
        string memory suffix = string.concat(" @", vm.toString(assetCount), " assets");
        _giveAndRegister(1, alice);
        _giveAndRegister(2, bob);
        _give(3, carol);
        _mature();
        _depositAll();

        _cool();
        uint256 before = gasleft();
        _register(3, carol);
        emit log_named_uint(string.concat("registerOperator", suffix), before - gasleft());

        _depositAll();
        registry.activate(2, 1);
        _cool();
        before = gasleft();
        router.syncOperator(2);
        emit log_named_uint(string.concat("syncOperator (upgrade)", suffix), before - gasleft());

        _cool();
        before = gasleft();
        _claim(2, tokens[0], bob);
        emit log_named_uint(string.concat("claimOperatorRewards", suffix), before - gasleft());

        _fund(tokens[0], 1 ether);
        _cool();
        before = gasleft();
        vm.prank(contributor);
        router.addRewards(address(tokens[0]), 1 ether);
        emit log_named_uint(string.concat("addRewards", suffix), before - gasleft());

        collection.transfer(1, outsider);
        _cool();
        before = gasleft();
        router.syncOperator(1);
        emit log_named_uint(string.concat("syncOperator (forfeit)", suffix), before - gasleft());
    }

    function _assets(uint256 count) private {
        delete tokens;
        for (uint256 i; i < count; ++i) {
            tokens.push(_newToken());
        }
    }

    function _depositAll() private {
        for (uint256 i; i < tokens.length; ++i) {
            _deposit(tokens[i], 1_000 ether);
        }
    }

    function _cool() private {
        vm.cool(address(router));
        vm.cool(address(collection));
        vm.cool(address(registry));
        vm.cool(address(statics));
        for (uint256 i; i < tokens.length; ++i) {
            vm.cool(address(tokens[i]));
        }
    }
}
