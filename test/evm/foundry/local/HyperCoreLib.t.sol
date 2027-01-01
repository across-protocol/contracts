// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import { Test } from "forge-std/Test.sol";

import { HyperCoreLib } from "../../../../contracts/libraries/HyperCoreLib.sol";
import { SafeCast } from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import { HyperCoreMockHelper } from "./HyperCoreMockHelper.sol";

// Wrapper contract to expose internal library functions for testing
contract HyperCoreLibWrapper {
    function maximumEVMSendAmountToAmounts(
        uint256 maximumEVMSendAmount,
        int8 decimalDiff
    ) external pure returns (uint256 amountEVMToSend, uint64 amountCoreToReceive) {
        return HyperCoreLib.maximumEVMSendAmountToAmounts(maximumEVMSendAmount, decimalDiff);
    }

    function isHyperEVMChain() external view returns (bool) {
        return HyperCoreLib.isHyperEVMChain();
    }

    function hypeCoreIndex() external view returns (uint32) {
        return HyperCoreLib.hypeCoreIndex();
    }

    function usdcCoreDepositWallet() external view returns (address) {
        return address(HyperCoreLib.usdcCoreDepositWallet());
    }

    function toSystemAddress(uint64 erc20CoreIndex) external view returns (address) {
        return HyperCoreLib.toSystemAddress(erc20CoreIndex);
    }

    function tryToSystemAddress(uint64 erc20CoreIndex) external view returns (address, bool) {
        return HyperCoreLib.tryToSystemAddress(erc20CoreIndex);
    }

    function isSystemAddress(address account) external pure returns (bool) {
        return HyperCoreLib.isSystemAddress(account);
    }

    function isCoreAmountSafeToBridge(
        uint64 erc20CoreIndex,
        uint64 coreAmount,
        uint64 coreBufferAmount
    ) external view returns (bool) {
        return HyperCoreLib.isCoreAmountSafeToBridge(erc20CoreIndex, coreAmount, coreBufferAmount);
    }

    function transferNativeEVMToSelfOnSpot(uint256 amountEVM) external returns (uint256, uint64) {
        return HyperCoreLib.transferNativeEVMToSelfOnSpot(amountEVM);
    }
}

contract HyperCoreLibTest is HyperCoreMockHelper {
    HyperCoreLibWrapper wrapper;

    function setUp() public {
        wrapper = new HyperCoreLibWrapper();
    }

    // ============ maximumEVMSendAmountToAmounts overflow tests ============

    // With decimalDiff == 0, Core amount equals EVM amount, so exceeding uint64.max reverts
    function testMaximumEVMSendAmountToAmounts_RevertsWhenCoreAmountExceedsUint64Max_ZeroDecimalDiff() public {
        uint256 tooLargeAmount = uint256(type(uint64).max) + 1;

        vm.expectRevert(abi.encodeWithSelector(SafeCast.SafeCastOverflowedUintDowncast.selector, 64, tooLargeAmount));
        wrapper.maximumEVMSendAmountToAmounts(tooLargeAmount, 0);
    }

    // With positive decimalDiff, Core amount = EVM / scale, so large EVM can still produce valid Core
    function testMaximumEVMSendAmountToAmounts_WorksWhenEVMExceedsUint64Max_PositiveDecimalDiff() public view {
        // EVM amount exceeds uint64.max but Core amount (after division) fits
        uint256 largeEVMAmount = uint256(type(uint64).max) + 1e6;
        int8 decimalDiff = 6;

        (uint256 amountEVMToSend, uint64 amountCoreToReceive) = wrapper.maximumEVMSendAmountToAmounts(
            largeEVMAmount,
            decimalDiff
        );

        // Core amount should be largeEVMAmount / 1e6, truncated for dust
        assertEq(amountEVMToSend, largeEVMAmount - (largeEVMAmount % 1e6));
        assertEq(amountCoreToReceive, uint64(amountEVMToSend / 1e6));
    }

    // With negative decimalDiff, Core amount = EVM * scale, can overflow even with smaller EVM values
    function testMaximumEVMSendAmountToAmounts_RevertsWhenCoreAmountExceedsUint64Max_NegativeDecimalDiff() public {
        // EVM amount that when scaled up exceeds uint64.max
        // uint64.max ~= 1.8e19, so with scale=1e6, any EVM amount > 1.8e13 will overflow
        uint256 evmAmount = uint256(type(uint64).max / 1e6) + 1; // Just over the limit
        int8 decimalDiff = -6;

        vm.expectRevert(abi.encodeWithSelector(SafeCast.SafeCastOverflowedUintDowncast.selector, 64, evmAmount * 1e6));
        wrapper.maximumEVMSendAmountToAmounts(evmAmount, decimalDiff);
    }

    // ============ maximumEVMSendAmountToAmounts boundary tests ============

    function testMaximumEVMSendAmountToAmounts_WorksAtUint64Max_ZeroDecimalDiff() public view {
        uint256 maxAmount = type(uint64).max;

        (uint256 amountEVMToSend, uint64 amountCoreToReceive) = wrapper.maximumEVMSendAmountToAmounts(maxAmount, 0);

        assertEq(amountEVMToSend, maxAmount);
        assertEq(amountCoreToReceive, type(uint64).max);
    }

    function testMaximumEVMSendAmountToAmounts_WorksAtBoundary_NegativeDecimalDiff() public view {
        // Maximum EVM amount that when scaled up equals exactly uint64.max
        uint256 evmAmount = type(uint64).max / 1e6;
        int8 decimalDiff = -6;

        (uint256 amountEVMToSend, uint64 amountCoreToReceive) = wrapper.maximumEVMSendAmountToAmounts(
            evmAmount,
            decimalDiff
        );

        assertEq(amountEVMToSend, evmAmount);
        assertEq(amountCoreToReceive, uint64(evmAmount * 1e6));
    }

    // ============ maximumEVMSendAmountToAmounts decimal conversion tests ============

    function testMaximumEVMSendAmountToAmounts_ZeroDecimalDiff() public view {
        uint256 amount = 1000e6;

        (uint256 amountEVMToSend, uint64 amountCoreToReceive) = wrapper.maximumEVMSendAmountToAmounts(amount, 0);

        assertEq(amountEVMToSend, amount);
        assertEq(amountCoreToReceive, uint64(amount));
    }

    function testMaximumEVMSendAmountToAmounts_PositiveDecimalDiff() public view {
        uint256 amount = 1000e12; // 1000 tokens with 12 decimals on EVM
        int8 decimalDiff = 6; // EVM 12 decimals, Core 6 decimals

        (uint256 amountEVMToSend, uint64 amountCoreToReceive) = wrapper.maximumEVMSendAmountToAmounts(
            amount,
            decimalDiff
        );

        assertEq(amountEVMToSend, amount);
        assertEq(amountCoreToReceive, uint64(1000e6));
    }

    function testMaximumEVMSendAmountToAmounts_TruncatesDust() public view {
        uint256 amount = 1000e12 + 123456; // Has dust (123456 < 1e6)
        int8 decimalDiff = 6;

        (uint256 amountEVMToSend, uint64 amountCoreToReceive) = wrapper.maximumEVMSendAmountToAmounts(
            amount,
            decimalDiff
        );

        assertEq(amountEVMToSend, 1000e12);
        assertEq(amountCoreToReceive, uint64(1000e6));
    }

    function testMaximumEVMSendAmountToAmounts_NegativeDecimalDiff() public view {
        uint256 amount = 1000;
        int8 decimalDiff = -6;

        (uint256 amountEVMToSend, uint64 amountCoreToReceive) = wrapper.maximumEVMSendAmountToAmounts(
            amount,
            decimalDiff
        );

        assertEq(amountEVMToSend, amount);
        assertEq(amountCoreToReceive, uint64(1000e6));
    }

    // ============ chain and HYPE helpers ============

    function testIsHyperEVMChain() public {
        vm.chainId(HyperCoreLib.HYPEREVM_CHAIN_ID);
        assertTrue(wrapper.isHyperEVMChain());

        vm.chainId(HyperCoreLib.HYPEREVM_TESTNET_CHAIN_ID);
        assertTrue(wrapper.isHyperEVMChain());

        vm.chainId(1);
        assertFalse(wrapper.isHyperEVMChain());
    }

    // The HYPE Core index differs between mainnet and testnet, which is why it can't be a constant at call sites
    function testHypeCoreIndex_DiffersOnTestnet() public {
        vm.chainId(HyperCoreLib.HYPEREVM_CHAIN_ID);
        assertEq(wrapper.hypeCoreIndex(), HyperCoreLib.HYPE_CORE_INDEX);

        vm.chainId(HyperCoreLib.HYPEREVM_TESTNET_CHAIN_ID);
        assertEq(wrapper.hypeCoreIndex(), HyperCoreLib.HYPE_CORE_INDEX_TESTNET);
    }

    // Off HyperEVM the index has no meaning, so resolving it should fail loudly, not default to mainnet
    function testHypeCoreIndex_RevertsOffHyperEVM() public {
        vm.chainId(1);
        vm.expectRevert(HyperCoreLib.UnsupportedChain.selector);
        wrapper.hypeCoreIndex();
    }

    // Circle deployed CoreDepositWallet at different addresses on mainnet and testnet; the mainnet one has no
    // code on testnet, so a single hardcoded address would revert every USDC deposit there
    function testUsdcCoreDepositWallet_DiffersOnTestnet() public {
        vm.chainId(HyperCoreLib.HYPEREVM_CHAIN_ID);
        assertEq(wrapper.usdcCoreDepositWallet(), HyperCoreLib.USDC_CORE_DEPOSIT_WALLET_ADDRESS);

        vm.chainId(HyperCoreLib.HYPEREVM_TESTNET_CHAIN_ID);
        assertEq(wrapper.usdcCoreDepositWallet(), HyperCoreLib.USDC_CORE_DEPOSIT_WALLET_ADDRESS_TESTNET);
    }

    // Off HyperEVM there is no CoreDepositWallet at all, so resolving one should fail loudly, not default to mainnet
    function testUsdcCoreDepositWallet_RevertsOffHyperEVM() public {
        vm.chainId(1);
        vm.expectRevert(HyperCoreLib.UnsupportedChain.selector);
        wrapper.usdcCoreDepositWallet();
    }

    // ============ toSystemAddress ============

    // HYPE reports no `evmContract`, so its branch has to be taken before the bridgeability check
    function testToSystemAddress_HypeIgnoresAbsentEvmContract() public {
        mockTokenInfoDefault(address(0), "HYPE", 8);

        vm.chainId(HyperCoreLib.HYPEREVM_CHAIN_ID);
        assertEq(wrapper.toSystemAddress(HyperCoreLib.HYPE_CORE_INDEX), HyperCoreLib.HYPE_SYSTEM_ADDRESS);

        vm.chainId(HyperCoreLib.HYPEREVM_TESTNET_CHAIN_ID);
        assertEq(wrapper.toSystemAddress(HyperCoreLib.HYPE_CORE_INDEX_TESTNET), HyperCoreLib.HYPE_SYSTEM_ADDRESS);
    }

    function testToSystemAddress_BridgeableTokenDerivesFromIndex() public {
        uint32 coreIndex = 42;
        mockTokenInfoDefault(makeAddr("erc20"), "TKN", 8);

        vm.chainId(HyperCoreLib.HYPEREVM_CHAIN_ID);
        assertEq(
            wrapper.toSystemAddress(coreIndex),
            address(uint160(HyperCoreLib.BASE_ASSET_BRIDGE_ADDRESS_UINT256 + coreIndex))
        );
    }

    // A token with no linked HyperEVM contract has no EVM side to credit, so the send would strand the funds
    function testToSystemAddress_RevertsWhenTokenNotBridgeable() public {
        uint32 coreIndex = 42;
        mockTokenInfoDefault(address(0), "TKN", 8);

        vm.chainId(HyperCoreLib.HYPEREVM_CHAIN_ID);
        vm.expectRevert(abi.encodeWithSelector(HyperCoreLib.TokenNotBridgeable.selector, coreIndex));
        wrapper.toSystemAddress(coreIndex);
    }

    // Ids beyond tokenInfo's uint32 domain (e.g. encoded outcome asset ids) cannot be resolved, so they
    // are rejected as unbridgeable before any precompile call — note no tokenInfo mock is set here.
    function testToSystemAddress_RevertsWhenIdExceedsTokenInfoDomain() public {
        uint64 outcomeAssetId = 100_000_000 + uint64(type(uint32).max) * 10 + 1;

        vm.chainId(HyperCoreLib.HYPEREVM_CHAIN_ID);
        vm.expectRevert(abi.encodeWithSelector(HyperCoreLib.TokenNotBridgeable.selector, outcomeAssetId));
        wrapper.toSystemAddress(outcomeAssetId);
    }

    // ============ tryToSystemAddress ============

    function testTryToSystemAddress_LinkedTokenIsBridgeable() public {
        uint32 coreIndex = 42;
        mockTokenInfoDefault(makeAddr("erc20"), "TKN", 8);
        vm.chainId(HyperCoreLib.HYPEREVM_CHAIN_ID);

        (address systemAddress, bool bridgeable) = wrapper.tryToSystemAddress(coreIndex);
        assertEq(systemAddress, address(uint160(HyperCoreLib.BASE_ASSET_BRIDGE_ADDRESS_UINT256 + coreIndex)));
        assertTrue(bridgeable);
    }

    // Same derived address as the linked case, but reported unbridgeable instead of reverting
    function testTryToSystemAddress_UnlinkedTokenIsNotBridgeable() public {
        uint32 coreIndex = 42;
        mockTokenInfoDefault(address(0), "TKN", 8);
        vm.chainId(HyperCoreLib.HYPEREVM_CHAIN_ID);

        (address systemAddress, bool bridgeable) = wrapper.tryToSystemAddress(coreIndex);
        assertEq(systemAddress, address(uint160(HyperCoreLib.BASE_ASSET_BRIDGE_ADDRESS_UINT256 + coreIndex)));
        assertFalse(bridgeable);
    }

    // Out-of-domain ids are reported unbridgeable before any precompile call — note no tokenInfo mock is set here
    function testTryToSystemAddress_IdBeyondTokenInfoDomainIsNotBridgeable() public {
        uint64 outcomeAssetId = 100_000_000 + uint64(type(uint32).max) * 10 + 1;
        vm.chainId(HyperCoreLib.HYPEREVM_CHAIN_ID);

        (address systemAddress, bool bridgeable) = wrapper.tryToSystemAddress(outcomeAssetId);
        assertEq(systemAddress, address(uint160(HyperCoreLib.BASE_ASSET_BRIDGE_ADDRESS_UINT256 + outcomeAssetId)));
        assertFalse(bridgeable);
    }

    // HYPE has no evmContract yet is always bridgeable, via its fixed system address — no tokenInfo mock is set here
    function testTryToSystemAddress_HypeIsAlwaysBridgeable() public {
        vm.chainId(HyperCoreLib.HYPEREVM_CHAIN_ID);
        (address systemAddress, bool bridgeable) = wrapper.tryToSystemAddress(HyperCoreLib.HYPE_CORE_INDEX);
        assertEq(systemAddress, HyperCoreLib.HYPE_SYSTEM_ADDRESS);
        assertTrue(bridgeable);

        vm.chainId(HyperCoreLib.HYPEREVM_TESTNET_CHAIN_ID);
        (systemAddress, bridgeable) = wrapper.tryToSystemAddress(HyperCoreLib.HYPE_CORE_INDEX_TESTNET);
        assertEq(systemAddress, HyperCoreLib.HYPE_SYSTEM_ADDRESS);
        assertTrue(bridgeable);
    }

    // ============ isSystemAddress ============

    // Structural only: every id `tryToSystemAddress` can derive an address for matches, linked or not — no
    // tokenInfo mock is set here
    function testIsSystemAddress_MatchesEveryDerivedAddress(uint64 erc20CoreIndex) public view {
        assertTrue(
            wrapper.isSystemAddress(address(uint160(HyperCoreLib.BASE_ASSET_BRIDGE_ADDRESS_UINT256 + erc20CoreIndex)))
        );
    }

    // HYPE's fixed address doesn't share the asset bridge prefix, so it is matched on its own
    function testIsSystemAddress_MatchesTheHypeSystemAddress() public view {
        assertTrue(wrapper.isSystemAddress(HyperCoreLib.HYPE_SYSTEM_ADDRESS));
    }

    function testIsSystemAddress_RejectsAddressesOutsideTheAssetBridgePrefix(address account) public view {
        vm.assume(account != HyperCoreLib.HYPE_SYSTEM_ADDRESS);
        vm.assume(uint160(account) >> 64 != HyperCoreLib.BASE_ASSET_BRIDGE_ADDRESS_UINT256 >> 64);
        assertFalse(wrapper.isSystemAddress(account));
    }

    // One bit either side of the uint64 id range, plus the neighbouring fixed addresses
    function testIsSystemAddress_RejectsNearMisses() public view {
        assertFalse(wrapper.isSystemAddress(address(uint160(HyperCoreLib.BASE_ASSET_BRIDGE_ADDRESS_UINT256 - 1))));
        assertFalse(
            wrapper.isSystemAddress(address(uint160(HyperCoreLib.BASE_ASSET_BRIDGE_ADDRESS_UINT256 + (1 << 64))))
        );
        assertFalse(wrapper.isSystemAddress(HyperCoreLib.CORE_WRITER_PRECOMPILE_ADDRESS));
        assertFalse(wrapper.isSystemAddress(address(0)));
    }

    // ============ isCoreAmountSafeToBridge ============

    // A predicate must answer, not revert: an unlinked token is reported unsafe even if its bridge address happens
    // to hold balance, so the fill path keeps its HyperEVM fallback and never reaches the reverting send
    function testIsCoreAmountSafeToBridge_ReturnsFalseForUnlinkedTokenInsteadOfReverting() public {
        vm.chainId(HyperCoreLib.HYPEREVM_CHAIN_ID);
        mockSpotBalanceDefault(10e8, 0, 0);

        mockTokenInfoDefault(address(0), "TKN", 8);
        assertFalse(wrapper.isCoreAmountSafeToBridge(42, 1, 0));

        mockTokenInfoDefault(makeAddr("erc20"), "TKN", 8);
        assertTrue(wrapper.isCoreAmountSafeToBridge(42, 9e8, 1e8));
        assertFalse(wrapper.isCoreAmountSafeToBridge(42, 9e8, 1e8 + 1));
    }

    // Out-of-domain ids are unsafe without any precompile call — no tokenInfo or spotBalance mock is set here
    function testIsCoreAmountSafeToBridge_ReturnsFalseForIdBeyondTokenInfoDomain() public {
        vm.chainId(HyperCoreLib.HYPEREVM_CHAIN_ID);
        assertFalse(wrapper.isCoreAmountSafeToBridge(100_000_000 + uint64(type(uint32).max) * 10 + 1, 1, 0));
    }

    // HYPE's bridge balance lives at its fixed system address, not the index-derived one
    function testIsCoreAmountSafeToBridge_ReadsHypeBalanceAtTheFixedSystemAddress() public {
        vm.chainId(HyperCoreLib.HYPEREVM_CHAIN_ID);
        uint64 hypeIndex = HyperCoreLib.HYPE_CORE_INDEX;
        HyperCoreLib.SpotBalance memory empty;
        HyperCoreLib.SpotBalance memory funded = HyperCoreLib.SpotBalance({ total: 10e8, hold: 0, entryNtl: 0 });

        vm.mockCall(
            HyperCoreLib.SPOT_BALANCE_PRECOMPILE_ADDRESS,
            abi.encode(address(uint160(HyperCoreLib.BASE_ASSET_BRIDGE_ADDRESS_UINT256 + hypeIndex)), hypeIndex),
            abi.encode(empty)
        );
        vm.mockCall(
            HyperCoreLib.SPOT_BALANCE_PRECOMPILE_ADDRESS,
            abi.encode(HyperCoreLib.HYPE_SYSTEM_ADDRESS, hypeIndex),
            abi.encode(funded)
        );

        assertTrue(wrapper.isCoreAmountSafeToBridge(hypeIndex, 5e8, 1e8));
    }

    // ============ transferNativeEVMToSelfOnSpot ============

    function testTransferNativeEVMToSelfOnSpot_CreditsTheHypeSystemAddress() public {
        vm.deal(address(wrapper), 1 ether);

        (uint256 sent, uint64 credited) = wrapper.transferNativeEVMToSelfOnSpot(0.4 ether);

        assertEq(sent, 0.4 ether);
        assertEq(credited, 0.4e8); // 18 EVM decimals -> 8 Core decimals
        assertEq(HyperCoreLib.HYPE_SYSTEM_ADDRESS.balance, 0.4 ether);
        assertEq(address(wrapper).balance, 0.6 ether);
    }

    // Core credits amountEVM / 1e10 and drops the remainder, so unaligned wei must stay in the caller, not be lost
    function testTransferNativeEVMToSelfOnSpot_RoundsDownAndKeepsDust() public {
        uint256 dust = 1e10 - 1;
        vm.deal(address(wrapper), 0.4 ether + dust);

        (uint256 sent, uint64 credited) = wrapper.transferNativeEVMToSelfOnSpot(0.4 ether + dust);

        assertEq(sent, 0.4 ether);
        assertEq(credited, 0.4e8);
        assertEq(HyperCoreLib.HYPE_SYSTEM_ADDRESS.balance, 0.4 ether);
        assertEq(address(wrapper).balance, dust);
    }

    // Below 1e10 wei nothing is representable on Core, so nothing should leave the caller
    function testTransferNativeEVMToSelfOnSpot_SendsNothingBelowOneCoreUnit() public {
        vm.deal(address(wrapper), 1 ether);

        (uint256 sent, uint64 credited) = wrapper.transferNativeEVMToSelfOnSpot(1e10 - 1);

        assertEq(sent, 0);
        assertEq(credited, 0);
        assertEq(HyperCoreLib.HYPE_SYSTEM_ADDRESS.balance, 0);
        assertEq(address(wrapper).balance, 1 ether);
    }

    function testTransferNativeEVMToSelfOnSpot_RevertsWhenTransferFails() public {
        vm.deal(address(wrapper), 1 ether);

        vm.expectRevert(HyperCoreLib.NativeTransferFailed.selector);
        wrapper.transferNativeEVMToSelfOnSpot(2 ether);
    }
}
