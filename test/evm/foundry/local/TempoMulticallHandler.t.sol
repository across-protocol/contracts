// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import { Test } from "forge-std/Test.sol";
import { IERC20 } from "@openzeppelin/contracts-v4/token/ERC20/IERC20.sol";
import { MulticallHandler } from "../../../../contracts/handlers/MulticallHandler.sol";
import { TempoMulticallHandler } from "../../../../contracts/handlers/TempoMulticallHandler.sol";
import { TempoLib } from "../../../../contracts/libraries/TempoLib.sol";

contract TempoMulticallHandlerTest is Test {
    TempoMulticallHandler handler;
    MulticallHandler.Instructions instructions;

    address registry = TempoLib.TIP403_REGISTRY;
    address guard = TempoLib.RECEIVE_POLICY_GUARD;
    address attacker = address(0xBAD);
    address fallbackRecipient = address(0x456);
    address token = address(0x789);
    address benignTarget = address(0xABC);

    // setReceivePolicy(senderPolicyId=0 /* reject all */, tokenFilterId=1 /* any token */, recoveryAuthority)
    bytes armCall;
    bytes benignCall = abi.encodeWithSignature("doSomething()");
    bytes claimCall = abi.encodeWithSignature("claim(address,bytes)", attacker, hex"");

    function setUp() public {
        handler = new TempoMulticallHandler();
        armCall = abi.encodeWithSignature("setReceivePolicy(uint64,uint64,address)", 0, 1, attacker);

        // Precompiles and the benign target need code so the handler's EOA check does not trip first.
        vm.etch(registry, hex"00");
        vm.etch(guard, hex"00");
        vm.mockCall(guard, claimCall, "");
        vm.etch(benignTarget, hex"00");
        vm.mockCall(registry, armCall, "");
        vm.mockCall(benignTarget, benignCall, "");
        vm.mockCall(token, abi.encodeWithSelector(IERC20.balanceOf.selector, address(handler)), abi.encode(5));
        vm.mockCall(token, abi.encodeWithSelector(IERC20.transfer.selector, fallbackRecipient, 5), abi.encode(true));
    }

    function _instructions(address target, bytes memory callData, address fallbackRecipient_) internal {
        delete instructions;
        instructions.calls.push(MulticallHandler.Call({ target: target, callData: callData, value: 0 }));
        instructions.fallbackRecipient = fallbackRecipient_;
    }

    function testRejectsRegistryTargetWithoutFallback() public {
        _instructions(registry, armCall, address(0));

        vm.expectRevert(abi.encodeWithSelector(TempoMulticallHandler.ForbiddenTarget.selector, registry));
        handler.handleV3AcrossMessage(token, 0, address(0), abi.encode(instructions));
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
        _instructions(guard, claimCall, address(0));

        vm.expectCall(guard, claimCall, 0);
        vm.expectRevert(abi.encodeWithSelector(TempoMulticallHandler.ForbiddenTarget.selector, guard));
        handler.handleV3AcrossMessage(token, 0, address(0), abi.encode(instructions));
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

    function testAllowsOtherTargets() public {
        _instructions(benignTarget, benignCall, address(0));

        vm.expectCall(benignTarget, benignCall, 1);
        handler.handleV3AcrossMessage(token, 0, address(0), abi.encode(instructions));
    }
}
