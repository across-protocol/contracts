// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import { Script } from "forge-std/Script.sol";
import { Test } from "forge-std/Test.sol";
import { console } from "forge-std/console.sol";
import { MulticallHandler } from "../../contracts/handlers/MulticallHandler.sol";
import { TempoMulticallHandler } from "../../contracts/handlers/TempoMulticallHandler.sol";
import { Constants } from "../utils/Constants.sol";

// How to run:
// 1. `source .env` where `.env` has MNEMONIC="x x x ... x" and ETHERSCAN_API_KEY="x" entries
// 2. FOUNDRY_PROFILE=counterfactual forge script script/periphery/DeployMulticallHandler.s.sol:DeployMulticallHandler --rpc-url $NODE_URL_1 -vvvv
// 3. Verify the above works in simulation mode.
// 4. Deploy on mainnet by adding --broadcast --verify flags.
// 5. FOUNDRY_PROFILE=counterfactual forge script script/periphery/DeployMulticallHandler.s.sol:DeployMulticallHandler --rpc-url $NODE_URL_1 --broadcast --verify -vvvv

contract DeployMulticallHandler is Script, Test, Constants {
    // CREATE2 addresses under FOUNDRY_PROFILE=counterfactual. Update them when the bytecode changes on purpose.
    address internal constant EXPECTED_HANDLER = 0x28d3c7bAaE87CE7650E85047cC57574059A99cE7;
    address internal constant EXPECTED_TEMPO_HANDLER = 0xBDc2f94976e7046cedbA77b36341C8aD3f933a88;

    function run() external {
        string memory deployerMnemonic = vm.envString("MNEMONIC");
        uint256 deployerPrivateKey = vm.deriveKey(deployerMnemonic, 0);

        // Get the current chain ID
        uint256 chainId = block.chainid;

        vm.startBroadcast(deployerPrivateKey);

        bytes32 salt = bytes32(uint256(0x12345678));
        // Tempo gets the variant that blocks the TIP-403 registry as a call target (see TempoMulticallHandler).
        bool isTempo = chainId == getChainId("TEMPO");
        MulticallHandler multicallHandler = isTempo
            ? new TempoMulticallHandler{ salt: salt }()
            : new MulticallHandler{ salt: salt }();

        // Log the deployed addresses
        console.log("Chain ID:", chainId);
        console.log("Multicall handler deployed to:", address(multicallHandler));

        vm.stopBroadcast();

        // zksolc bytecode and CREATE2 derivation differ, so the zksync profile is not pinned.
        if (keccak256(bytes(vm.envOr("FOUNDRY_PROFILE", string("")))) != keccak256("zksync")) {
            vm.assertEq(
                address(multicallHandler),
                isTempo ? EXPECTED_TEMPO_HANDLER : EXPECTED_HANDLER,
                "Unexpected address: set FOUNDRY_PROFILE=counterfactual and check dependencies"
            );
        }
    }
}
