// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import { Test } from "forge-std/Test.sol";
import { PrecompileLib } from "../src/PrecompileLib.sol";
import { CoreWriterLib } from "../src/CoreWriterLib.sol";
import { HLConversions } from "../src/common/HLConversions.sol";
import { HLConstants } from "../src/common/HLConstants.sol";
import { HyperCore } from "./simulation/HyperCore.sol";
import { CoreSimulatorLib } from "./simulation/CoreSimulatorLib.sol";

/**
 * @title BaseSimulatorTest
 * @notice Base test contract that sets up the HyperCore simulation
 */
abstract contract BaseSimulatorTest is Test {
    using PrecompileLib for address;
    using HLConversions for *;

    HyperCore public hyperCore;

    // Common token addresses
    address public constant USDT0 = 0xB8CE59FC3717ada4C02eaDF9682A9e934F625ebb;
    address public constant uBTC = 0x9FDBdA0A5e284c32744D2f17Ee5c74B284993463;
    address public constant uETH = 0xBe6727B535545C67d5cAa73dEa54865B92CF7907;
    address public constant uSOL = 0x068f321Fa8Fb9f0D135f290Ef6a3e2813e1c8A29;

    // Common token indices
    uint64 public constant USDC_TOKEN = 0;
    uint64 public constant HYPE_TOKEN = 150;

    address user = makeAddr("user");

    // How far behind the latest block to fork Hyperliquid. Blocks come about a second apart.
    uint256 internal constant FORK_BLOCKS_BEHIND = 10;

    function setUp() public virtual {
        _forkHyperliquid();

        hyperCore = CoreSimulatorLib.init();

        hyperCore.forceAccountActivation(user);
        hyperCore.forceSpot(user, USDC_TOKEN, 1000e8);
        hyperCore.forcePerpBalance(user, 1000e6);
    }

    /**
     * @notice Forks Hyperliquid a few blocks behind its latest block.
     * @dev The public RPC is served by more than one node. A fork at the latest block asks for the latest block
     * number and then for that block, and a node that has not reached it yet answers "invalid block height". A
     * block that is a few behind is one that every node has.
     */
    function _forkHyperliquid() private {
        string memory hyperliquidRpc = "https://rpc.hyperliquid.xyz/evm";
        // The result is the block number as the bytes of its hex digits: 0x3276a83 comes back as 03276a83.
        bytes memory latest = vm.rpc(hyperliquidRpc, "eth_blockNumber", "[]");
        uint256 latestBlock = uint256(bytes32(latest)) >> (8 * (32 - latest.length));
        vm.createSelectFork(hyperliquidRpc, latestBlock - FORK_BLOCKS_BEHIND);
    }
}
