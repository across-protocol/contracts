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
    bytes32 internal constant SALT = bytes32(uint256(0x12345678));

    /// @notice Checks the address this build would deploy to on the current chain. Needs no key or RPC.
    function check() external view {
        bytes memory initCode = block.chainid == getChainId("TEMPO")
            ? type(TempoMulticallHandler).creationCode
            : type(MulticallHandler).creationCode;
        _checkAddress(vm.computeCreate2Address(SALT, keccak256(initCode)));
    }

    function run() external {
        string memory deployerMnemonic = vm.envString("MNEMONIC");
        uint256 deployerPrivateKey = vm.deriveKey(deployerMnemonic, 0);

        // Get the current chain ID
        uint256 chainId = block.chainid;

        vm.startBroadcast(deployerPrivateKey);

        // Tempo gets the variant that blocks the TIP-403 registry as a call target (see TempoMulticallHandler).
        MulticallHandler multicallHandler = chainId == getChainId("TEMPO")
            ? new TempoMulticallHandler{ salt: SALT }()
            : new MulticallHandler{ salt: SALT }();

        // Log the deployed addresses
        console.log("Chain ID:", chainId);
        console.log("Multicall handler deployed to:", address(multicallHandler));

        vm.stopBroadcast();

        _checkAddress(address(multicallHandler));
    }

    function _checkAddress(address actual) private view {
        // zksolc bytecode and CREATE2 derivation differ, so the zksync profile is not pinned.
        if (keccak256(bytes(vm.envOr("FOUNDRY_PROFILE", string("")))) == keccak256("zksync")) return;

        string memory expected = vm.readFile("script/periphery/expected-create2-addresses.json");
        string memory key = string.concat(".MulticallHandler.", vm.toString(block.chainid));
        if (!vm.keyExists(expected, key)) key = ".MulticallHandler.default";
        vm.assertEq(
            actual,
            vm.parseJsonAddress(expected, key),
            "Address changed: use FOUNDRY_PROFILE=counterfactual and a clean install, or update expected-create2-addresses.json if intended"
        );
    }
}
