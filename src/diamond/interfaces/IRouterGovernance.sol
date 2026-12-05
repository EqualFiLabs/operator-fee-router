// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.38;

import {IRouterErrors} from "./IRouterErrors.sol";
import {IRouterEvents} from "./IRouterEvents.sol";

/// @notice Authority handover, finalization and Maturity Delay configuration.
interface IRouterGovernance is IRouterErrors, IRouterEvents {
    function authority() external view returns (address);
    function pendingAuthority() external view returns (address);
    function nominateAuthority(address nominee) external;
    function cancelAuthorityTransfer() external;
    function acceptAuthority() external;
    function renounceAuthority() external;
    function finalize() external;
    function finalized() external view returns (bool);
    function setMaturityDelay(uint64 delay) external;
    function maturityDelay() external view returns (uint64);
}
