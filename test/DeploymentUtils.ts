import { expect } from "chai";
import { DEPLOYMENTS, getContractInfoFromAddress } from "../src/DeploymentUtils";

describe("getContractInfoFromAddress", () => {
  const hubPoolAddress = DEPLOYMENTS["1"].contracts.HubPool.address;

  for (const address of [hubPoolAddress, hubPoolAddress.toLowerCase(), `0x${hubPoolAddress.slice(2).toUpperCase()}`]) {
    it(`finds HubPool using ${address}`, () => {
      expect(getContractInfoFromAddress(address)).to.deep.equal({ chainId: 1, contractName: "HubPool" });
    });
  }

  it("preserves the original input in the not-found error", () => {
    const address = "0x0123456789AbCdEf0123456789AbCdEf01234567";
    expect(() => getContractInfoFromAddress(address)).to.throw(
      `Contract ${address} not found in deployed-addresses.json`
    );
  });

  it("detects multiple EVM deployments even when their address casing differs", () => {
    const contracts = DEPLOYMENTS["1"].contracts;
    const contractName = "CaseInsensitiveLookupDuplicate";
    contracts[contractName] = { address: hubPoolAddress.toLowerCase(), block_number: 0 };
    try {
      for (const address of [hubPoolAddress, hubPoolAddress.toLowerCase()]) {
        expect(() => getContractInfoFromAddress(address)).to.throw(`Multiple deployments found for ${address}`);
      }
    } finally {
      delete contracts[contractName];
    }
  });

  for (const { network, chainId, contractName } of [
    { network: "Solana", chainId: 34268394551451, contractName: "SvmSpoke" },
    { network: "TRON", chainId: 728126428, contractName: "SpokePool" },
  ]) {
    const address = DEPLOYMENTS[chainId.toString()].contracts[contractName].address;

    it(`finds the exact ${network} Base58 address`, () => {
      expect(getContractInfoFromAddress(address)).to.deep.equal({ chainId, contractName });
    });

    it(`rejects a case-altered ${network} Base58 address`, () => {
      const lowerCaseAddress = address.toLowerCase();
      expect(() => getContractInfoFromAddress(lowerCaseAddress)).to.throw(
        `Contract ${lowerCaseAddress} not found in deployed-addresses.json`
      );
    });
  }

  it("continues to reject identical Base58 addresses deployed on multiple networks", () => {
    const address = DEPLOYMENTS["34268394551451"].contracts.MessageTransmitter.address;
    expect(() => getContractInfoFromAddress(address)).to.throw(`Multiple deployments found for ${address}`);
  });
});
