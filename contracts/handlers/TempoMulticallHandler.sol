// SPDX-License-Identifier: GPL-3.0-only
pragma solidity ^0.8.0;

import { MulticallHandler } from "./MulticallHandler.sol";
import { TempoLib } from "../libraries/TempoLib.sol";

/**
 * @title TempoMulticallHandler
 * @notice Tempo-specific variant of `MulticallHandler` that refuses to call the TIP-403 registry or guard.
 * @dev On Tempo, any account can call `TIP403Registry.setReceivePolicy(senderPolicyId, tokenFilterId,
 *      recoveryAuthority)` to set a receive policy on itself. A TIP-20 transfer into an account whose policy
 *      rejects it still returns success, but the tokens are parked in the ReceivePolicyGuard and only the
 *      policy's `recoveryAuthority` can claim them. Since `handleV3AcrossMessage` lets anyone make this handler
 *      call any target, an attacker could set a reject-all policy on the handler naming themselves as recovery
 *      authority, after which every fill delivered to the handler would be diverted to them while the SpokePool
 *      still records the fill as complete. Blocking the registry as a call target closes that path; the handler
 *      has no legitimate reason to manage its own receive policy. The ReceivePolicyGuard is blocked as well: the
 *      handler can never be a legitimate recovery authority, so it has no reason to claim from it either.
 * @custom:security-contact bugs@across.to
 */
contract TempoMulticallHandler is MulticallHandler {
    error ForbiddenTarget(address target);

    /// @dev TEMPO OVERRIDE: the parent accepts every target.
    function _validateCallTarget(address target) internal pure override {
        if (TempoLib.isForbiddenTarget(target)) revert ForbiddenTarget(target);
    }
}
