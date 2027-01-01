#!/bin/sh

# Fails if a code, dependency or compiler change moves a CREATE2 address recorded in
# script/periphery/expected-create2-addresses.json. Runs offline and reports every script that fails.

export FOUNDRY_PROFILE=counterfactual
export MNEMONIC="test test test test test test test test test test test junk"

# The counterfactual config resolves every chain's RPC URL on load, though nothing here connects to one.
for id in $(sed -n 's/.*{NODE_URL_\([0-9]*\)}.*/\1/p' script/counterfactual/config.toml); do
    export "NODE_URL_$id=http://localhost"
done

status=0
check() {
    forge script "$@" || status=1
}

check script/periphery/DeployMulticallHandler.s.sol:DeployMulticallHandler
check script/periphery/DeployMulticallHandler.s.sol:DeployMulticallHandler --chain-id 4217
check script/periphery/DeployAcrossEventEmitter.s.sol:DeployAcrossEventEmitter
for chain in 1 324 4217; do
    check script/periphery/DeploySpokePoolPeriphery.s.sol:DeploySpokePoolPeriphery --sig "check()" --chain-id $chain
    check script/periphery/DeploySpokePoolPeriphery.s.sol:DeploySwapProxy --sig "check()" --chain-id $chain
done
check script/DeployTransferProxy.s.sol:DeployTransferProxy
check script/counterfactual/CheckCounterfactualAddresses.s.sol:CheckCounterfactualAddresses --chain-id 1

exit $status
