// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import { CounterfactualConfig } from "./CounterfactualConfig.sol";
import { AdminWithdrawManager } from "../../contracts/periphery/counterfactual/AdminWithdrawManager.sol";
import { CounterfactualDepositCCTP } from "../../contracts/periphery/counterfactual/CounterfactualDepositCCTP.sol";
import { CounterfactualDepositFactory } from "../../contracts/periphery/counterfactual/CounterfactualDepositFactory.sol";
import { CounterfactualDepositOFT } from "../../contracts/periphery/counterfactual/CounterfactualDepositOFT.sol";
import { CounterfactualDepositSpokePool } from "../../contracts/periphery/counterfactual/CounterfactualDepositSpokePool.sol";
import { CounterfactualDepositVanillaCCTP } from "../../contracts/periphery/counterfactual/CounterfactualDepositVanillaCCTP.sol";
import { WithdrawImplementation } from "../../contracts/periphery/counterfactual/WithdrawImplementation.sol";

/// @notice Checks offline that the counterfactual contracts still build to their recorded CREATE2 addresses.
/// Run through scripts/checkCreate2Addresses.sh, which sets the environment it needs.
contract CheckCounterfactualAddresses is CounterfactualConfig {
    /// @dev Account that deployed the live contracts; it is part of their constructor arguments.
    address internal constant DEPLOYER = 0x9A8f92a830A5cB89a3816e3D267CB7791c16b04D;

    function run() external {
        address proxy = _predictBeaconProxy(DEPLOYER);
        _check("CounterfactualBeacon", _beaconProxyInitCode(DEPLOYER));
        _check("CounterfactualDeposit", _dispatcherInitCode(proxy));
        _check(
            "CounterfactualDepositFactory",
            abi.encodePacked(type(CounterfactualDepositFactory).creationCode, abi.encode(proxy))
        );
        _check(
            "AdminWithdrawManager",
            abi.encodePacked(type(AdminWithdrawManager).creationCode, abi.encode(DEPLOYER, DEPLOYER, _loadSigner()))
        );
        _check("WithdrawImplementation", type(WithdrawImplementation).creationCode);
        _check("CounterfactualDepositSpokePool", type(CounterfactualDepositSpokePool).creationCode);
        _check("CounterfactualDepositCCTP", type(CounterfactualDepositCCTP).creationCode);
        _check("CounterfactualDepositOFT", type(CounterfactualDepositOFT).creationCode);
        _check("CounterfactualDepositVanillaCCTP", type(CounterfactualDepositVanillaCCTP).creationCode);
    }

    function _check(string memory name, bytes memory initCode) private {
        checkCreate2Address(name, _predictCreate2(_deploySalt(), initCode));
    }
}
