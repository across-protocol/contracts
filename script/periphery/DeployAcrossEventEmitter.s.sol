// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import { Script } from "forge-std/Script.sol";
import { Test } from "forge-std/Test.sol";
import { console } from "forge-std/console.sol";
import { AcrossEventEmitter } from "../../contracts/periphery/AcrossEventEmitter.sol";
import { Constants } from "../utils/Constants.sol";

// How to run:
// 1. `source .env` where `.env` has MNEMONIC="x x x ... x" and ETHERSCAN_API_KEY="x" entries
// 2. FOUNDRY_PROFILE=counterfactual forge script script/periphery/DeployAcrossEventEmitter.s.sol:DeployAcrossEventEmitter --rpc-url $NODE_URL_1 -vvvv
// 3. Verify the above works in simulation mode.
// 4. Deploy on mainnet by adding --broadcast --verify flags.
// 5. FOUNDRY_PROFILE=counterfactual FOUNDRY_SRC=contracts forge script script/periphery/DeployAcrossEventEmitter.s.sol:DeployAcrossEventEmitter --rpc-url $NODE_URL_1 --broadcast --verify -vvvv
contract DeployAcrossEventEmitter is Script, Test, Constants {
    bytes32 internal constant SALT = bytes32(uint256(0x1234));

    /// @notice Checks the address this build would deploy to. Needs no key or RPC.
    function check() external view {
        checkCreate2Address(
            "AcrossEventEmitter",
            vm.computeCreate2Address(SALT, keccak256(type(AcrossEventEmitter).creationCode))
        );
    }

    function run() external {
        string memory deployerMnemonic = vm.envString("MNEMONIC");
        uint256 deployerPrivateKey = vm.deriveKey(deployerMnemonic, 0);

        // Get the current chain ID
        uint256 chainId = block.chainid;

        vm.startBroadcast(deployerPrivateKey);

        AcrossEventEmitter eventEmitter = new AcrossEventEmitter{ salt: SALT }();

        // Log the deployed addresses
        console.log("Chain ID:", chainId);
        console.log("Across event emitter deployed to:", address(eventEmitter));

        vm.stopBroadcast();

        checkCreate2Address("AcrossEventEmitter", address(eventEmitter));
    }
}
