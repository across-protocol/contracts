// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.0;

import { SpokePoolPeriphery, SwapProxy } from "./SpokePoolPeriphery.sol";
import { IPermit2 } from "../external/interfaces/IPermit2.sol";
import { TempoLib } from "../libraries/TempoLib.sol";

/**
 * @title Tempo_SwapProxy
 * @notice Tempo variant of `SwapProxy` that refuses Tempo precompiles other than TIP-20 tokens and the stablecoin
 *         DEX as an exchange.
 * @dev `performSwap` is callable by anyone with an arbitrary `exchange`, so without this check a caller could make
 *      the proxy call `setReceivePolicy` on itself with a reject-all policy. Every later swap's output would then be
 *      parked in the ReceivePolicyGuard instead of arriving here, and `swapAndBridge` would revert on the output
 *      check until the policy is cleared. The check fails closed (see `TempoLib.isDeniedCallTarget`). See
 *      `TempoMulticallHandler` for the same hazard on the fill path.
 * @custom:security-contact bugs@across.to
 */
contract Tempo_SwapProxy is SwapProxy {
    constructor(address _permit2) SwapProxy(_permit2) {} // solhint-disable-line no-empty-blocks

    /// @dev TEMPO OVERRIDE: the parent accepts every exchange other than permit2.
    function _validateExchange(address exchange) internal view override {
        if (TempoLib.isDeniedCallTarget(exchange)) revert InvalidExchange();
    }
}

/**
 * @title Tempo_SpokePoolPeriphery
 * @notice Tempo variant of `SpokePoolPeriphery` whose constructor-deployed swap proxy is a `Tempo_SwapProxy`.
 * @dev Nothing else differs from the mainline periphery; it makes no caller-chosen calls of its own.
 * @custom:security-contact bugs@across.to
 */
contract Tempo_SpokePoolPeriphery is SpokePoolPeriphery {
    // solhint-disable-next-line no-empty-blocks
    constructor(IPermit2 _permit2, address _multicall3) SpokePoolPeriphery(_permit2, _multicall3) {}

    function _deploySwapProxy(address _permit2) internal override returns (SwapProxy) {
        return new Tempo_SwapProxy(_permit2);
    }
}
