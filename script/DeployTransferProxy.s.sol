// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import { Script } from "forge-std/Script.sol";
import { Test } from "forge-std/Test.sol";
import { console } from "forge-std/console.sol";
import { TransferProxy } from "../contracts/TransferProxy.sol";
import { Constants } from "./utils/Constants.sol";

// How to run:
// 1. `source .env` where `.env` has MNEMONIC="x x x ... x" and ETHERSCAN_API_KEY="x" entries
// 2. FOUNDRY_PROFILE=counterfactual forge script script/DeployTransferProxy.s.sol:DeployTransferProxy --rpc-url $NODE_URL_1 -vvvv
// 3. Verify the above works in simulation mode.
// 4. Deploy on mainnet by adding --broadcast --verify flags.
// 5. FOUNDRY_PROFILE=counterfactual forge script script/DeployTransferProxy.s.sol:DeployTransferProxy --rpc-url $NODE_URL_1 --broadcast --verify -vvvv

contract DeployTransferProxy is Script, Test, Constants {
    bytes32 internal constant SALT = bytes32(uint256(0x1234));

    /// @notice Checks the address this build would deploy to. Needs no key or RPC.
    function check() external view {
        checkCreate2Address(
            "TransferProxy",
            vm.computeCreate2Address(SALT, keccak256(type(TransferProxy).creationCode))
        );
    }

    function run() external {
        string memory deployerMnemonic = vm.envString("MNEMONIC");
        uint256 deployerPrivateKey = vm.deriveKey(deployerMnemonic, 0);

        vm.startBroadcast(deployerPrivateKey);

        TransferProxy transferProxy = new TransferProxy{ salt: SALT }();

        console.log("Chain ID:", block.chainid);
        console.log("TransferProxy deployed to:", address(transferProxy));

        vm.stopBroadcast();

        checkCreate2Address("TransferProxy", address(transferProxy));
    }
}
