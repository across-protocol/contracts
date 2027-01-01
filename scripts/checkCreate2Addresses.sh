#!/bin/sh

# Fails if a code, dependency or compiler change moves a CREATE2 address recorded in
# script/periphery/expected-create2-addresses.json. Runs offline and reports every script that fails.

export FOUNDRY_PROFILE=counterfactual

# The counterfactual config resolves every chain's RPC URL on load, though nothing here connects to one.
chains=$(sed -n 's/.*{NODE_URL_\([0-9]*\)}.*/\1/p' script/counterfactual/config.toml)
for id in ${chains:?none found in config.toml}; do
    export "NODE_URL_$id=http://localhost"
done

status=0
check() {
    forge script "$@" || status=1
}

for chain in 1 4217; do
    check script/periphery/DeployMulticallHandler.s.sol:DeployMulticallHandler --sig "check()" --chain-id $chain
done
# Permit2 and the signer are set per chain. Tron is built with its own compiler.
for chain in $chains; do
    [ "$chain" = 728126428 ] && continue
    check script/periphery/DeploySpokePoolPeriphery.s.sol:DeploySpokePoolPeriphery --sig "check()" --chain-id $chain
    check script/periphery/DeploySpokePoolPeriphery.s.sol:DeploySwapProxy --sig "check()" --chain-id $chain
    check script/counterfactual/CheckCounterfactualAddresses.s.sol:CheckCounterfactualAddresses --chain-id $chain
done
check script/periphery/DeployAcrossEventEmitter.s.sol:DeployAcrossEventEmitter --sig "check()"
check script/DeployTransferProxy.s.sol:DeployTransferProxy --sig "check()"

exit $status
