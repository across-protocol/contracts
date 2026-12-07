// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import { Test } from "forge-std/Test.sol";
import { IERC20 } from "@openzeppelin/contracts-v4/token/ERC20/IERC20.sol";
import { MulticallHandler } from "../../../../contracts/handlers/MulticallHandler.sol";
import { TempoMulticallHandler } from "../../../../contracts/handlers/TempoMulticallHandler.sol";
import { TempoLib, ITIP403Registry, IReceivePolicyGuard } from "../../../../contracts/libraries/TempoLib.sol";

contract TempoMulticallHandlerTest is Test {
    TempoMulticallHandler handler;
    MulticallHandler.Instructions instructions;

    address registry = TempoLib.TIP403_REGISTRY;
    address guard = TempoLib.RECEIVE_POLICY_GUARD;
    address keychain = TempoLib.ACCOUNT_KEYCHAIN;
    address dex = TempoLib.STABLECOIN_DEX;
    // A TIP-20 token other than pathUSD: the reserved prefix followed by token id 1.
    address tip20 = address((uint160(TempoLib.TIP20_PREFIX) << 64) | 1);
    // A precompile this library does not know about (Tempo's ZoneFactory), identified only by its code marker.
    address unknownPrecompile = 0x5aF2000000000000000000000000000000000000;
    address attacker = address(0xBAD);
    address fallbackRecipient = address(0x456);
    address token = address(0x789);
    address benignTarget = address(0xABC);

    // setReceivePolicy(senderPolicyId=0 /* reject all */, tokenFilterId=1 /* any token */, recoveryAuthority)
    bytes armCall = abi.encodeCall(ITIP403Registry.setReceivePolicy, (0, 1, attacker));
    bytes claimCall = abi.encodeCall(IReceivePolicyGuard.claim, (attacker, hex""));
    bytes benignCall = abi.encodeWithSignature("doSomething()");

    function setUp() public {
        handler = new TempoMulticallHandler();

        // Every Tempo precompile holds the single byte 0xef as code; ordinary contracts hold real bytecode.
        address[6] memory precompiles = [registry, guard, keychain, dex, tip20, unknownPrecompile];
        for (uint256 i = 0; i < precompiles.length; ++i) vm.etch(precompiles[i], hex"ef");
        vm.etch(benignTarget, hex"00");

        vm.mockCall(registry, armCall, "");
        vm.mockCall(guard, claimCall, "");
        vm.mockCall(keychain, benignCall, "");
        vm.mockCall(unknownPrecompile, benignCall, "");
        vm.mockCall(dex, benignCall, "");
        vm.mockCall(tip20, benignCall, "");
        vm.mockCall(benignTarget, benignCall, "");
        vm.mockCall(token, abi.encodeWithSelector(IERC20.balanceOf.selector, address(handler)), abi.encode(5));
        vm.mockCall(token, abi.encodeWithSelector(IERC20.transfer.selector, fallbackRecipient, 5), abi.encode(true));
    }

    function _instructions(address target, bytes memory callData, address fallbackRecipient_) internal {
        delete instructions;
        instructions.calls.push(MulticallHandler.Call({ target: target, callData: callData, value: 0 }));
        instructions.fallbackRecipient = fallbackRecipient_;
    }

    function _expectDenied(address target, bytes memory callData) internal {
        _instructions(target, callData, address(0));
        vm.expectCall(target, callData, 0);
        vm.expectRevert(abi.encodeWithSelector(TempoMulticallHandler.ForbiddenTarget.selector, target));
        handler.handleV3AcrossMessage(token, 0, address(0), abi.encode(instructions));
    }

    function _expectAllowed(address target, bytes memory callData) internal {
        _instructions(target, callData, address(0));
        vm.expectCall(target, callData, 1);
        handler.handleV3AcrossMessage(token, 0, address(0), abi.encode(instructions));
    }

    function testRejectsRegistryTargetWithoutFallback() public {
        _expectDenied(registry, armCall);
    }

    function testRejectsRegistryTargetWithFallback() public {
        _instructions(registry, armCall, fallbackRecipient);

        // The registry is never called; the batch fails and leftover tokens go to the fallback recipient.
        vm.expectCall(registry, armCall, 0);
        vm.expectCall(token, abi.encodeWithSelector(IERC20.transfer.selector, fallbackRecipient, 5));
        vm.expectEmit(false, false, false, true, address(handler));
        emit MulticallHandler.CallsFailed(instructions.calls, fallbackRecipient);
        handler.handleV3AcrossMessage(token, 5, address(0), abi.encode(instructions));
    }

    function testRejectsGuardTarget() public {
        _expectDenied(guard, claimCall);
    }

    function testRejectsListedAccountConfigPrecompile() public {
        _expectDenied(keychain, benignCall);
    }

    function testRejectsUnknownPrecompileByCodeMarker() public {
        _expectDenied(unknownPrecompile, benignCall);
    }

    function testRejectsRegistryTargetViaMakeCallWithBalance() public {
        bytes memory selfCall = abi.encodeWithSelector(
            handler.makeCallWithBalance.selector,
            registry,
            armCall,
            0,
            new MulticallHandler.Replacement[](0)
        );
        _instructions(address(handler), selfCall, address(0));

        // ForbiddenTarget surfaces as CallReverted because it reverts inside the self-call made by attemptCalls.
        vm.expectCall(registry, armCall, 0);
        vm.expectRevert(abi.encodeWithSelector(MulticallHandler.CallReverted.selector, 0, instructions.calls));
        handler.handleV3AcrossMessage(token, 0, address(0), abi.encode(instructions));
    }

    function testAllowsTIP20Token() public {
        _expectAllowed(tip20, benignCall);
    }

    function testAllowsStablecoinDex() public {
        _expectAllowed(dex, benignCall);
    }

    function testAllowsOtherTargets() public {
        _expectAllowed(benignTarget, benignCall);
    }
}
