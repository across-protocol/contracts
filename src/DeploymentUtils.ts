import * as deployments_ from "../broadcast/deployed-addresses.json";

/** Mapping: chainId -> contracts ->  contractName -> { address, blockNumber }. */
export type Deployments = Record<
  string,
  {
    chain_name: string;
    contracts: Record<string, { address: string; block_number: number; transaction_hash?: string | undefined }>;
  }
>;

export const DEPLOYMENTS: Readonly<Deployments> = deployments_.chains;

/**
 * Returns the deployed address of any contract on any network.
 */
export function getDeployedAddress(
  contractName: string,
  networkId: number | string,
  throwOnError = true
): string | undefined {
  const address = DEPLOYMENTS[networkId.toString()]?.contracts[contractName]?.address;
  if (!address && throwOnError) {
    throw new Error(`Contract ${contractName} not found on ${networkId} in deployed-addresses.json`);
  }

  return address;
}

/**
 * Returns all active deployments for a given contract name across all chains.
 * Each result contains chainId, address, and blockNumber.
 */
export function getAllDeployedAddresses(
  contractName: string
): Array<{ chainId: number; address: string; blockNumber: number }> {
  const results: Array<{ chainId: number; address: string; blockNumber: number }> = [];
  Object.keys(DEPLOYMENTS).forEach((_chainId) => {
    const info = DEPLOYMENTS[_chainId]?.contracts[contractName];
    if (info?.address) {
      results.push({ chainId: Number(_chainId), address: info.address, blockNumber: info.block_number });
    }
  });
  return results;
}

/**
 * Returns the deployment block number of any contract on any network.
 */
export function getDeployedBlockNumber(contractName: string, networkId: number): number {
  try {
    return DEPLOYMENTS[networkId.toString()]?.contracts[contractName]?.block_number;
  } catch (_) {
    throw new Error(`Contract ${contractName} not found on ${networkId} in deployed-addresses.json`);
  }
}

/**
 * Returns the chainId and contract name for a given contract address.
 * EVM hex addresses are matched case-insensitively; other address formats must match exactly.
 */
export function getContractInfoFromAddress(contractAddress: string): { chainId: number; contractName: string } {
  const returnValue: { chainId: number; contractName: string }[] = [];
  const normalizeAddress = (address: string) => (/^0x[0-9a-f]{40}$/i.test(address) ? address.toLowerCase() : address);
  const normalizedAddress = normalizeAddress(contractAddress);

  Object.keys(DEPLOYMENTS).forEach((_chainId) =>
    Object.keys(DEPLOYMENTS[_chainId]?.contracts).forEach((_contractName) => {
      const address = DEPLOYMENTS[_chainId]?.contracts[_contractName]?.address;
      if (address !== undefined && normalizeAddress(address) === normalizedAddress)
        returnValue.push({ chainId: Number(_chainId), contractName: _contractName });
    })
  );
  if (returnValue.length === 0) throw new Error(`Contract ${contractAddress} not found in deployed-addresses.json`);
  if (returnValue.length > 1) throw new Error(`Multiple deployments found for ${contractAddress}`);
  return returnValue[0];
}
