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
    function run() external {
        // The default profile embeds a metadata hash in the bytecode, so the CREATE2 address would vary by checkout.
        vm.assertNotEq(
            vm.envOr("FOUNDRY_PROFILE", string("default")),
            string("default"),
            "Set FOUNDRY_PROFILE=counterfactual"
        );

        string memory deployerMnemonic = vm.envString("MNEMONIC");
        uint256 deployerPrivateKey = vm.deriveKey(deployerMnemonic, 0);

        // Get the current chain ID
        uint256 chainId = block.chainid;

        vm.startBroadcast(deployerPrivateKey);

        bytes32 salt = bytes32(uint256(0x12345678));
        // Tempo gets the variant that blocks the TIP-403 registry as a call target (see TempoMulticallHandler).
        MulticallHandler multicallHandler = chainId == getChainId("TEMPO")
            ? new TempoMulticallHandler{ salt: salt }()
            : new MulticallHandler{ salt: salt }();

        // Log the deployed addresses
        console.log("Chain ID:", chainId);
        console.log("Multicall handler deployed to:", address(multicallHandler));

        vm.stopBroadcast();
    }
}
