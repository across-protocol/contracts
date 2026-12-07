// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

/**
 * @title TempoLib
 * @notice Tempo (chain 4217) system precompiles. Addresses from tempoxyz/tempo `crates/contracts/src/precompiles/mod.rs`;
 *         receive-policy interface from `tip403_registry.rs` (TIP-1028, live since the T6 upgrade).
 * @dev Mirrors `TempoPrecompiles` in the v5 repo; keep the two in sync.
 */
library TempoLib {
    address internal constant TIP403_REGISTRY = 0x403c000000000000000000000000000000000000;
    address internal constant RECEIVE_POLICY_GUARD = 0xB10C000000000000000000000000000000000000;
    address internal constant ACCOUNT_KEYCHAIN = 0xaAAAaaAA00000000000000000000000000000000;
    address internal constant CONFIGURABLE_ACCOUNT = 0xAACC000000000000000000000000000000000000;
    address internal constant ADDRESS_REGISTRY = 0xfDC0000000000000000000000000000000000000;
    address internal constant FEE_MANAGER = 0xfeEC000000000000000000000000000000000000;
    address internal constant NONCE_MANAGER = 0x4e4F4E4345000000000000000000000000000000;
    address internal constant STORAGE_CREDITS = 0x1060000000000000000000000000000000000000;
    address internal constant TIP20_FACTORY = 0x20Fc000000000000000000000000000000000000;
    address internal constant STABLECOIN_DEX = 0xDEc0000000000000000000000000000000000000;

    /// @dev Every Tempo precompile account holds the single byte `0xef` as code. EIP-3541 forbids deploying code
    ///      that starts with it and an EIP-7702 delegation is 23 bytes, so this hash identifies precompiles only.
    bytes32 internal constant PRECOMPILE_CODEHASH = keccak256(hex"ef");

    /// @dev TIP-20 tokens deploy at `TIP20_PREFIX (12 bytes) || 8-byte id`; pathUSD is id 0. TIP-1047 reserves the
    ///      prefix against CREATE, CREATE2 and EIP-7702, so nothing else can sit under it.
    uint96 internal constant TIP20_PREFIX = 0x20C000000000000000000000;

    function isTIP20(address token) internal pure returns (bool) {
        return uint96(uint160(token) >> 64) == TIP20_PREFIX;
    }

    /// @dev Precompiles known to write `msg.sender`-keyed account state (inbound policy, keys, account config,
    ///      fee/nonce/credit settings) or release policy-blocked funds. No Across contract that makes caller-chosen
    ///      calls has a reason to reach them. Listed explicitly so the denial survives a change to the code marker.
    function isAccountConfigPrecompile(address target) internal pure returns (bool) {
        return
            target == TIP403_REGISTRY ||
            target == RECEIVE_POLICY_GUARD ||
            target == ACCOUNT_KEYCHAIN ||
            target == CONFIGURABLE_ACCOUNT ||
            target == ADDRESS_REGISTRY ||
            target == FEE_MANAGER ||
            target == NONCE_MANAGER ||
            target == STORAGE_CREDITS ||
            target == TIP20_FACTORY;
    }

    /// @dev Fails closed: the known list above, plus every other precompile (by its `0xef` code marker) except
    ///      TIP-20 tokens and the stablecoin DEX, so a precompile added by a later hardfork is denied too. The
    ///      EXTCODEHASH warms the target for the CALL that follows, so the extra gas is negligible.
    function isDeniedCallTarget(address target) internal view returns (bool) {
        if (isAccountConfigPrecompile(target)) return true;
        return target.codehash == PRECOMPILE_CODEHASH && !isTIP20(target) && target != STABLECOIN_DEX;
    }
}

/// @notice TIP-403 registry receive-policy surface (TIP-1028).
interface ITIP403Registry {
    enum PolicyType {
        WHITELIST,
        BLACKLIST,
        COMPOUND
    }

    enum BlockedReason {
        NONE,
        TOKEN_FILTER,
        RECEIVE_POLICY
    }

    event ReceivePolicyUpdated(
        address indexed account,
        uint64 senderPolicyId,
        uint64 tokenFilterId,
        address recoveryAuthority
    );

    /// @dev Sets the caller's own inbound policy. Built-in ids: 0 = always-reject, 1 = always-allow.
    function setReceivePolicy(uint64 senderPolicyId, uint64 tokenFilterId, address recoveryAuthority) external;

    function receivePolicy(
        address account
    )
        external
        view
        returns (
            bool hasReceivePolicy,
            uint64 senderPolicyId,
            PolicyType senderPolicyType,
            uint64 tokenFilterId,
            PolicyType tokenFilterType,
            address recoveryAuthority
        );

    function validateReceivePolicy(
        address token,
        address sender,
        address receiver
    ) external view returns (bool authorized, BlockedReason blockedReason);
}

/// @notice Holds TIP-20 funds a receive policy blocked; `claim` is the recovery authority's (or, with a zero
///         authority, the originator's) release.
interface IReceivePolicyGuard {
    function claim(address to, bytes calldata receipt) external;

    function balanceOf(bytes calldata receipt) external view returns (uint256 amount);
}
