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
}
