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
import { TempoLib } from "../../../../contracts/libraries/TempoLib.sol";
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
    MockDex dex;
    MintableERC20 tokenIn;
    MintableERC20 tokenOut;

    address registry = TempoLib.TIP403_REGISTRY;
    address guard = TempoLib.RECEIVE_POLICY_GUARD;
    address attacker = address(0xBAD);
    uint256 constant AMOUNT = 100e6;

    // setReceivePolicy(senderPolicyId=0 /* reject all */, tokenFilterId=1 /* any token */, recoveryAuthority)
    bytes armCall = abi.encodeWithSignature("setReceivePolicy(uint64,uint64,address)", 0, 1, attacker);

    function setUp() public {
        tokenIn = new MintableERC20("In", "IN", 6);
        tokenOut = new MintableERC20("Out", "OUT", 6);
        dex = new MockDex();
        periphery = new Tempo_SpokePoolPeriphery(IPermit2(new MockPermit2()), address(new Multicall3()));
        swapProxy = periphery.swapProxy();

        vm.etch(registry, hex"00");
        vm.mockCall(registry, armCall, "");
        vm.etch(guard, hex"00");
        tokenIn.mint(address(swapProxy), AMOUNT);
    }

    function testDeploysTempoSwapProxy() public {
        // Immutables are baked into runtime code, so an identically-constructed Tempo_SwapProxy must match byte for byte.
        address fresh = address(new Tempo_SwapProxy(address(swapProxy.permit2())));
        assertEq(address(swapProxy).code, fresh.code);
    }

    function testRejectsRegistryAsExchange() public {
        // Anyone can call performSwap; the registry must be refused before any approval or transfer is made.
        vm.expectCall(registry, armCall, 0);
        vm.expectRevert(SwapProxy.InvalidExchange.selector);
        vm.prank(attacker);
        swapProxy.performSwap(
            address(tokenIn),
            address(tokenOut),
            AMOUNT,
            registry,
            SpokePoolPeripheryInterface.TransferType.Approval,
            armCall
        );
        assertEq(tokenIn.allowance(address(swapProxy), registry), 0);
    }

    function testRejectsGuardAsExchange() public {
        bytes memory claimCall = abi.encodeWithSignature("claim(address,bytes)", attacker, hex"");
        vm.mockCall(guard, claimCall, "");

        vm.expectCall(guard, claimCall, 0);
        vm.expectRevert(SwapProxy.InvalidExchange.selector);
        vm.prank(attacker);
        swapProxy.performSwap(
            address(tokenIn),
            address(tokenOut),
            AMOUNT,
            guard,
            SpokePoolPeripheryInterface.TransferType.Approval,
            claimCall
        );
    }

    function testAllowsOtherExchanges() public {
        bytes memory swapCall = abi.encodeCall(MockDex.swap, (tokenOut, AMOUNT));
        vm.prank(address(periphery));
        uint256 out = swapProxy.performSwap(
            address(tokenIn),
            address(tokenOut),
            AMOUNT,
            address(dex),
            SpokePoolPeripheryInterface.TransferType.Approval,
            swapCall
        );
        assertEq(out, AMOUNT);
        assertEq(tokenOut.balanceOf(address(periphery)), AMOUNT);
    }
}
