// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import { Test } from "forge-std/Test.sol";
import { IERC20 } from "@openzeppelin/contracts-v4/token/ERC20/IERC20.sol";

import { SwapProxy } from "../../../../contracts/periphery/SpokePoolPeriphery.sol";
import {
    Tempo_SpokePoolPeriphery,
    Tempo_SwapProxy
} from "../../../../contracts/periphery/Tempo_SpokePoolPeriphery.sol";
import { SpokePoolPeripheryInterface } from "../../../../contracts/interfaces/SpokePoolPeripheryInterface.sol";
import { TempoLib, ITIP403Registry, IReceivePolicyGuard } from "../../../../contracts/libraries/TempoLib.sol";
import { IPermit2 } from "../../../../contracts/external/interfaces/IPermit2.sol";
import { MockPermit2 } from "../../../../contracts/test/MockPermit2.sol";
import { MintableERC20 } from "../../../../contracts/test/MockERC20.sol";
import { Multicall3 } from "../../../../contracts/external/Multicall3.sol";

/// @dev Minimal exchange: pays out whatever output it is asked for.
contract MockDex {
    function swap(MintableERC20 tokenOut, uint256 amountOut) external {
        tokenOut.mint(msg.sender, amountOut);
    }
}

contract Tempo_SpokePoolPeripheryTest is Test {
    Tempo_SpokePoolPeriphery periphery;
    SwapProxy swapProxy;
    MockDex mockDex;
    MintableERC20 tokenIn;
    MintableERC20 tokenOut;

    address registry = TempoLib.TIP403_REGISTRY;
    address guard = TempoLib.RECEIVE_POLICY_GUARD;
    address dex = TempoLib.STABLECOIN_DEX;
    // A precompile this library does not know about (Tempo's ZoneFactory), identified only by its code marker.
    address unknownPrecompile = 0x5aF2000000000000000000000000000000000000;
    address attacker = address(0xBAD);
    uint256 constant AMOUNT = 100e6;

    // setReceivePolicy(senderPolicyId=0 /* reject all */, tokenFilterId=1 /* any token */, recoveryAuthority)
    bytes armCall = abi.encodeCall(ITIP403Registry.setReceivePolicy, (0, 1, attacker));
    bytes claimCall = abi.encodeCall(IReceivePolicyGuard.claim, (attacker, hex""));
    bytes dexCall = abi.encodeCall(MockDex.swap, (MintableERC20(address(0)), 0));

    function setUp() public {
        tokenIn = new MintableERC20("In", "IN", 6);
        tokenOut = new MintableERC20("Out", "OUT", 6);
        mockDex = new MockDex();
        periphery = new Tempo_SpokePoolPeriphery(IPermit2(new MockPermit2()), address(new Multicall3()));
        swapProxy = periphery.swapProxy();

        // Every Tempo precompile holds the single byte 0xef as code.
        vm.etch(registry, hex"ef");
        vm.etch(guard, hex"ef");
        vm.etch(dex, hex"ef");
        vm.etch(unknownPrecompile, hex"ef");
        vm.mockCall(registry, armCall, "");
        vm.mockCall(guard, claimCall, "");
        vm.mockCall(unknownPrecompile, dexCall, "");
        vm.mockCall(dex, dexCall, "");
        tokenIn.mint(address(swapProxy), AMOUNT);
    }

    function testDeploysTempoSwapProxy() public {
        // Immutables are baked into runtime code, so an identically-constructed Tempo_SwapProxy must match byte for byte.
        address fresh = address(new Tempo_SwapProxy(address(swapProxy.permit2())));
        assertEq(address(swapProxy).code, fresh.code);
    }

    function _swap(address exchange, bytes memory callData) internal returns (uint256) {
        return
            swapProxy.performSwap(
                address(tokenIn),
                address(tokenOut),
                AMOUNT,
                exchange,
                SpokePoolPeripheryInterface.TransferType.Approval,
                callData
            );
    }

    /// @dev Anyone can call performSwap; a denied exchange must be refused before any approval or transfer is made.
    function _expectDenied(address exchange, bytes memory callData) internal {
        vm.expectCall(exchange, callData, 0);
        vm.expectRevert(SwapProxy.InvalidExchange.selector);
        vm.prank(attacker);
        _swap(exchange, callData);
        assertEq(tokenIn.allowance(address(swapProxy), exchange), 0);
    }

    function testRejectsRegistryAsExchange() public {
        _expectDenied(registry, armCall);
    }

    function testRejectsGuardAsExchange() public {
        _expectDenied(guard, claimCall);
    }

    function testRejectsUnknownPrecompileAsExchange() public {
        _expectDenied(unknownPrecompile, dexCall);
    }

    function testAllowsStablecoinDexAsExchange() public {
        // The DEX pays nothing here, so the swap returns 0 output, but it is reached: no InvalidExchange revert.
        vm.expectCall(dex, dexCall, 1);
        vm.prank(address(periphery));
        assertEq(_swap(dex, dexCall), 0);
    }

    function testAllowsOtherExchanges() public {
        vm.prank(address(periphery));
        assertEq(_swap(address(mockDex), abi.encodeCall(MockDex.swap, (tokenOut, AMOUNT))), AMOUNT);
        assertEq(tokenOut.balanceOf(address(periphery)), AMOUNT);
    }
}
