// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IDiamondCut} from "./IDiamondCut.sol";
import {IDiamondLoupe} from "./IDiamondLoupe.sol";
import {IGenesisRoles} from "./IGenesisRoles.sol";
import {IOperators} from "./IOperators.sol";
import {IRewardAssets} from "./IRewardAssets.sol";
import {IRewardDeposits} from "./IRewardDeposits.sol";
import {IRouterGovernance} from "./IRouterGovernance.sol";
import {IRouterViews} from "./IRouterViews.sol";

/// @notice Complete external surface of the Operator Fee Router Diamond.
interface IOperatorFeeRouterDiamond is
    IERC165,
    IDiamondCut,
    IDiamondLoupe,
    IRouterGovernance,
    IRewardAssets,
    IRewardDeposits,
    IOperators,
    IRouterViews,
    IGenesisRoles
{}
