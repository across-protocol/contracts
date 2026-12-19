// SPDX-License-Identifier: GPL-3.0-only
pragma solidity ^0.8.0;

import { MulticallHandler } from "./MulticallHandler.sol";
import { TempoLib } from "../libraries/TempoLib.sol";

/**
 * @title TempoMulticallHandler
 * @notice Tempo-specific variant of `MulticallHandler` that refuses to call Tempo precompiles other than TIP-20
 *         tokens and the stablecoin DEX.
 * @dev On Tempo, any account can call `TIP403Registry.setReceivePolicy(senderPolicyId, tokenFilterId,
 *      recoveryAuthority)` to set a receive policy on itself. A TIP-20 transfer into an account whose policy
 *      rejects it still returns success, but the tokens are parked in the ReceivePolicyGuard and only the
 *      policy's `recoveryAuthority` can claim them. Since `handleV3AcrossMessage` lets anyone make this handler
 *      call any target, an attacker could set a reject-all policy on the handler naming themselves as recovery
 *      authority, after which every fill delivered to the handler would be diverted to them while the SpokePool
 *      still records the fill as complete. Blocking the registry as a call target closes that path; the handler
 *      has no legitimate reason to manage its own receive policy. The check fails closed (see
 *      `TempoLib.isDeniedCallTarget`): every precompile is denied except the TIP-20 tokens and DEX the handler
 *      needs, so a precompile added by a later hardfork cannot become a new way to mutate the handler's account.
 * @custom:security-contact bugs@across.to
 */
contract TempoMulticallHandler is MulticallHandler {
    error ForbiddenTarget(address target);

    /// @dev TEMPO OVERRIDE: the parent accepts every target.
    function _validateCallTarget(address target) internal view override {
        if (TempoLib.isDeniedCallTarget(target)) revert ForbiddenTarget(target);
    }
}
