// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

/**
 * @title TempoLib
 * @notice Tempo (chain 4217) system-contract addresses shared by the Tempo-specific contract variants.
 */
library TempoLib {
    /// @notice TIP-403 registry precompile. `setReceivePolicy` lets `msg.sender` persistently divert its own inbound
    /// TIP-20 transfers to the ReceivePolicyGuard, so no Across contract that makes caller-chosen calls may target it.
    address internal constant TIP403_REGISTRY = 0x403c000000000000000000000000000000000000;

    /// @notice ReceivePolicyGuard precompile that holds transfers blocked by a receive policy. Only the recovery
    /// authority named in the receiver's policy can `claim` from it, so no Across contract has business calling it.
    address internal constant RECEIVE_POLICY_GUARD = 0xB10C000000000000000000000000000000000000;

    /// @notice True for the TIP-403 system contracts that a contract making caller-chosen calls must refuse to target.
    function isForbiddenTarget(address target) internal pure returns (bool) {
        return target == TIP403_REGISTRY || target == RECEIVE_POLICY_GUARD;
    }
}
