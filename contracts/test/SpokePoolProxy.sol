// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import { ERC1967Proxy as OpenZeppelinProxy } from "@openzeppelin/contracts-v4/proxy/ERC1967/ERC1967Proxy.sol";

/**
 * @notice The proxy that tests deploy a SpokePool behind: OpenZeppelin's, as script/utils/DeploymentUtils.sol deploys
 * it, declared here so that this package publishes it among its own test contracts.
 * @dev The file is not named for the contract, so that it does not displace OpenZeppelin's artifact in Foundry's
 * output.
 */
contract ERC1967Proxy is OpenZeppelinProxy {
    constructor(address implementation, bytes memory data) payable OpenZeppelinProxy(implementation, data) {}
}
