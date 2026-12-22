// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { SafeCast } from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import { ICoreDepositWallet } from "../external/interfaces/ICoreDepositWallet.sol";

interface ICoreWriter {
    function sendRawAction(bytes calldata data) external;
}

library HyperCoreLib {
    using SafeERC20 for IERC20;

    // Time-in-Force order types
    enum Tif {
        None, // invalid
        ALO, // Add Liquidity Only
        GTC, // Good-Till-Cancel
        IOC // Immediate-or-Cancel
    }

    struct SpotBalance {
        uint64 total;
        uint64 hold; // Unused in this implementation
        uint64 entryNtl; // Unused in this implementation
    }

    struct TokenInfo {
        string name;
        uint64[] spots;
        uint64 deployerTradingFeeShare;
        address deployer;
        address evmContract;
        uint8 szDecimals;
        uint8 weiDecimals;
        int8 evmExtraWeiDecimals;
    }

    struct CoreUserExists {
        bool exists;
    }

    // Base asset bridge addresses
    address public constant BASE_ASSET_BRIDGE_ADDRESS = 0x2000000000000000000000000000000000000000;
    uint256 public constant BASE_ASSET_BRIDGE_ADDRESS_UINT256 = uint256(uint160(BASE_ASSET_BRIDGE_ADDRESS));

    // Precompile addresses
    address public constant SPOT_BALANCE_PRECOMPILE_ADDRESS = 0x0000000000000000000000000000000000000801;
    address public constant SPOT_PX_PRECOMPILE_ADDRESS = 0x0000000000000000000000000000000000000808;
    address public constant CORE_USER_EXISTS_PRECOMPILE_ADDRESS = 0x0000000000000000000000000000000000000810;
    address public constant TOKEN_INFO_PRECOMPILE_ADDRESS = 0x000000000000000000000000000000000000080C;
    address public constant CORE_WRITER_PRECOMPILE_ADDRESS = 0x3333333333333333333333333333333333333333;

    // USDC. Circle's CoreDepositWallet is deployed at a different address on mainnet and testnet.
    address public constant USDC_CORE_DEPOSIT_WALLET_ADDRESS = 0x6B9E773128f453f5c2C60935Ee2DE2CBc5390A24;
    address public constant USDC_CORE_DEPOSIT_WALLET_ADDRESS_TESTNET = 0x0B80659a4076E9E93C7DbE0f10675A16a3e5C206;
    uint64 public constant USDC_CORE_INDEX = 0;

    // Native HYPE. Unlike every other token, HYPE bridges through a fixed system address rather than one
    // derived from its Core index, and that index differs between mainnet and testnet.
    address public constant HYPE_SYSTEM_ADDRESS = 0x2222222222222222222222222222222222222222;
    uint32 public constant HYPE_CORE_INDEX = 150;
    uint32 public constant HYPE_CORE_INDEX_TESTNET = 1105;
    // HYPE has 18 decimals on HyperEVM and 8 on HyperCore, so only EVM amounts aligned to 1e10 wei are representable
    int8 public constant HYPE_DECIMAL_DIFF = 10;

    // HyperEVM chain ids. The precompiles and CoreWriter below only exist on these chains.
    uint256 public constant HYPEREVM_CHAIN_ID = 999;
    uint256 public constant HYPEREVM_TESTNET_CHAIN_ID = 998;

    // CoreWriter action headers
    bytes4 public constant LIMIT_ORDER_HEADER = 0x01000001; // version=1, action=1
    bytes4 public constant SPOT_SEND_HEADER = 0x01000006; // version=1, action=6
    bytes4 public constant CANCEL_BY_CLOID_HEADER = 0x0100000B; // version=1, action=11
    bytes4 public constant SEND_ASSET_TO_DEX_HEADER = 0x0100000D; // version=1, action=13

    // HyperCore protocol constants
    uint32 public constant CORE_SPOT_DEX_ID = type(uint32).max;

    // Errors
    error LimitPxIsZero();
    error OrderSizeIsZero();
    error InvalidTif();
    error SpotBalancePrecompileCallFailed();
    error CoreUserExistsPrecompileCallFailed();
    error TokenInfoPrecompileCallFailed();
    error SpotPxPrecompileCallFailed();
    error InsufficientAmountForAccountActivation();
    error TokenNotBridgeable(uint64 erc20CoreIndex);
    error NativeTransferFailed();
    error UnsupportedChain();

    /**
     * @notice Transfer `amountEVM` from HyperEVM to `to` on HyperCore.
     * @dev Returns the amount credited on Core in Core units (post conversion).
     * @param erc20EVMAddress The address of the ERC20 token on HyperEVM
     * @param erc20CoreIndex The HyperCore index id of the token to transfer
     * @param to The address to receive tokens on HyperCore
     * @param amountEVM The amount to transfer on HyperEVM
     * @param decimalDiff The decimal difference of evmDecimals - coreDecimals
     * @param destinationDex The destination DEX on HyperCore
     * @param accountActivationFeeCore Present if we have to pay for account activation of `to` (meaning we're reducing our send amount)
     * @return amountEVMSent The amount sent on HyperEVM
     * @return amountCoreToReceive The amount credited on Core in Core units (post conversion)
     */
    function transferERC20EVMToCore(
        address erc20EVMAddress,
        uint64 erc20CoreIndex,
        address to,
        uint256 amountEVM,
        int8 decimalDiff,
        uint32 destinationDex,
        uint64 accountActivationFeeCore
    ) internal returns (uint256 amountEVMSent, uint64 amountCoreToReceive) {
        // if the transfer amount exceeds the bridge balance, this wil revert
        (uint256 _amountEVMToSend, uint64 _amountCoreToReceive) = maximumEVMSendAmountToAmounts(amountEVM, decimalDiff);
        if (_amountCoreToReceive <= accountActivationFeeCore) revert InsufficientAmountForAccountActivation();

        if (_amountEVMToSend != 0) {
            if (erc20CoreIndex == USDC_CORE_INDEX) {
                // USDC flow takes care of account creation fee for us, we don't need to reduce `_amountEVMToSend`
                ICoreDepositWallet depositWallet = usdcCoreDepositWallet();
                IERC20(erc20EVMAddress).forceApprove(address(depositWallet), _amountEVMToSend);
                if (to == address(this)) {
                    depositWallet.deposit(_amountEVMToSend, destinationDex);
                } else {
                    depositWallet.depositFor(to, _amountEVMToSend, destinationDex);
                }
            } else {
                IERC20(erc20EVMAddress).safeTransfer(toSystemAddress(erc20CoreIndex), _amountEVMToSend);
                // Transfer the tokens from this contract on HyperCore to the `to` address on HyperCore
                if (to != address(this) || destinationDex != CORE_SPOT_DEX_ID) {
                    transferERC20CoreToCore(
                        erc20CoreIndex,
                        to,
                        _amountCoreToReceive - accountActivationFeeCore,
                        CORE_SPOT_DEX_ID,
                        destinationDex
                    );
                }
            }
        }

        return (_amountEVMToSend, _amountCoreToReceive - accountActivationFeeCore);
    }

    /**
     * @notice Bridges `amountEVM` of `erc20` from this address on HyperEVM to this address on HyperCore on the Spot DEX.
     * @dev Returns the amount sent on HyperEVM and the amount credited on Core in Core units (post conversion).
     * @dev The decimal difference is evmDecimals - coreDecimals
     * @param erc20EVMAddress The address of the ERC20 token on HyperEVM
     * @param erc20CoreIndex The HyperCore index id of the token to transfer
     * @param amountEVM The amount to transfer on HyperEVM
     * @param decimalDiff The decimal difference of evmDecimals - coreDecimals
     * @return amountEVMSent The amount sent on HyperEVM
     * @return amountCoreToReceive The amount credited on Core in Core units (post conversion)
     */
    function transferERC20EVMToSelfOnSpot(
        address erc20EVMAddress,
        uint64 erc20CoreIndex,
        uint256 amountEVM,
        int8 decimalDiff
    ) internal returns (uint256 amountEVMSent, uint64 amountCoreToReceive) {
        (amountEVMSent, amountCoreToReceive) = transferERC20EVMToSelfOnCore(
            erc20EVMAddress,
            erc20CoreIndex,
            amountEVM,
            decimalDiff,
            CORE_SPOT_DEX_ID
        );
    }

    /**
     * @notice Bridges `amountEVM` of `erc20` from this address on HyperEVM to this address on HyperCore.
     * @dev Returns the amount credited on Core in Core units (post conversion).
     * @dev The decimal difference is evmDecimals - coreDecimals
     * @param erc20EVMAddress The address of the ERC20 token on HyperEVM
     * @param erc20CoreIndex The HyperCore index id of the token to transfer
     * @param amountEVM The amount to transfer on HyperEVM
     * @param decimalDiff The decimal difference of evmDecimals - coreDecimals
     * @param destinationDex The destination DEX on HyperCore
     * @return amountEVMSent The amount sent on HyperEVM
     * @return amountCoreToReceive The amount credited on Core in Core units (post conversion)
     */
    function transferERC20EVMToSelfOnCore(
        address erc20EVMAddress,
        uint64 erc20CoreIndex,
        uint256 amountEVM,
        int8 decimalDiff,
        uint32 destinationDex
    ) internal returns (uint256 amountEVMSent, uint64 amountCoreToReceive) {
        return
            transferERC20EVMToCore(
                erc20EVMAddress,
                erc20CoreIndex,
                address(this),
                amountEVM,
                decimalDiff,
                destinationDex,
                // Contracts that are using this function HAVE to have their accounts created already
                0
            );
    }

    /**
     * @notice Bridges up to `amountEVM` of native HYPE from this address on HyperEVM to this address on HyperCore.
     * @dev A native transfer to the HYPE system address credits the sender's spot HYPE on Core. Core only credits
     *      whole multiples of 1e10 wei and silently drops the remainder, so, like the ERC20 path, this rounds the
     *      amount down before sending and leaves the dust in the calling contract. Sends nothing if the aligned
     *      amount is zero.
     * @param amountEVM The maximum amount of native HYPE to transfer, in EVM wei.
     * @return amountEVMSent The amount actually sent on HyperEVM, in wei
     * @return amountCoreToReceive The amount credited on Core, in Core units
     */
    function transferNativeEVMToSelfOnSpot(
        uint256 amountEVM
    ) internal returns (uint256 amountEVMSent, uint64 amountCoreToReceive) {
        (amountEVMSent, amountCoreToReceive) = maximumEVMSendAmountToAmounts(amountEVM, HYPE_DECIMAL_DIFF);
        if (amountEVMSent == 0) return (0, 0);
        (bool success, ) = HYPE_SYSTEM_ADDRESS.call{ value: amountEVMSent }("");
        if (!success) revert NativeTransferFailed();
    }

    /**
     * @notice Transfers tokens from this contract on HyperCore to the `to` address on HyperCore on the Spot DEX.
     * @param erc20CoreIndex The HyperCore index id of the token
     * @param to The address to receive tokens on HyperCore
     * @param amountCore The amount to transfer on HyperCore
     */
    function transferERC20SpotToSpot(uint64 erc20CoreIndex, address to, uint64 amountCore) internal {
        transferERC20CoreToCore(erc20CoreIndex, to, amountCore, CORE_SPOT_DEX_ID, CORE_SPOT_DEX_ID);
    }

    /**
     * @notice Transfers tokens from this contract on HyperCore to the `to` address on HyperCore
     * @param erc20CoreIndex The HyperCore index id of the token
     * @param to The address to receive tokens on HyperCore
     * @param amountCore The amount to transfer on HyperCore
     * @param sourceDex The source DEX on HyperCore
     * @param destinationDex The destination DEX on HyperCore
     */
    function transferERC20CoreToCore(
        uint64 erc20CoreIndex,
        address to,
        uint64 amountCore,
        uint32 sourceDex,
        uint32 destinationDex
    ) internal {
        bytes memory action;
        bytes memory payload;

        if (destinationDex == CORE_SPOT_DEX_ID && sourceDex == CORE_SPOT_DEX_ID) {
            action = abi.encode(to, erc20CoreIndex, amountCore);
            payload = abi.encodePacked(SPOT_SEND_HEADER, action);
        } else {
            action = abi.encode(to, address(0), sourceDex, destinationDex, erc20CoreIndex, amountCore);
            payload = abi.encodePacked(SEND_ASSET_TO_DEX_HEADER, action);
        }

        ICoreWriter(CORE_WRITER_PRECOMPILE_ADDRESS).sendRawAction(payload);
    }

    /**
     * @notice Activate a user account on HyperCore from HyperEVM.
     * @param erc20EVMAddress The address of the ERC20 token on HyperEVM.
     * @param erc20CoreIndex The HyperCore index id of the token to transfer.
     * @param user The address to activate on HyperCore.
     * @param amountEVM The amount to transfer on HyperEVM.
     */
    function activateCoreAccountFromEVM(
        address erc20EVMAddress,
        uint64 erc20CoreIndex,
        address user,
        uint256 amountEVM
    ) internal {
        if (erc20CoreIndex == USDC_CORE_INDEX) {
            ICoreDepositWallet depositWallet = usdcCoreDepositWallet();
            IERC20(erc20EVMAddress).forceApprove(address(depositWallet), amountEVM);
            depositWallet.depositFor(user, amountEVM, CORE_SPOT_DEX_ID);
        } else {
            IERC20(erc20EVMAddress).safeTransfer(toSystemAddress(erc20CoreIndex), amountEVM);
            // Transfer 1 wei to user on HyperCore to activate account
            transferERC20CoreToCore(erc20CoreIndex, user, 1, CORE_SPOT_DEX_ID, CORE_SPOT_DEX_ID);
        }
    }

    /**
     * @notice Submit a limit order on HyperCore.
     * @dev Expects price & size already scaled by 1e8 per HyperCore spec.
     * @param asset The asset index of the order
     * @param isBuy Whether the order is a buy order
     * @param limitPriceX1e8 The limit price of the order scaled by 1e8
     * @param sizeX1e8 The size of the order scaled by 1e8
     * @param reduceOnly If true, only reduce existing position rather than opening a new opposing order
     * @param tif Time-in-Force: ALO, GTC, IOC (None invalid)
     * @param cloid The client order id of the order, 0 means no cloid
     */
    function submitLimitOrder(
        uint32 asset,
        bool isBuy,
        uint64 limitPriceX1e8,
        uint64 sizeX1e8,
        bool reduceOnly,
        Tif tif,
        uint128 cloid
    ) internal {
        // Basic sanity checks
        if (limitPriceX1e8 == 0) revert LimitPxIsZero();
        if (sizeX1e8 == 0) revert OrderSizeIsZero();
        if (tif == Tif.None || uint8(tif) > uint8(type(Tif).max)) revert InvalidTif();

        // Encode the action
        bytes memory encodedAction = abi.encode(asset, isBuy, limitPriceX1e8, sizeX1e8, reduceOnly, uint8(tif), cloid);

        // Prefix with the limit-order header
        bytes memory data = abi.encodePacked(LIMIT_ORDER_HEADER, encodedAction);

        // Enqueue limit order to HyperCore via CoreWriter precompile
        ICoreWriter(CORE_WRITER_PRECOMPILE_ADDRESS).sendRawAction(data);
    }

    /**
     * @notice Enqueue a cancel-order-by-CLOID for a given asset.
     * @param asset The asset index of the order
     * @param cloid The client order id of the order
     */
    function cancelOrderByCloid(uint32 asset, uint128 cloid) internal {
        // Encode the action
        bytes memory encodedAction = abi.encode(asset, cloid);

        // Prefix with the cancel-by-cloid header
        bytes memory data = abi.encodePacked(CANCEL_BY_CLOID_HEADER, encodedAction);

        // Enqueue cancel order by CLOID to HyperCore via CoreWriter precompile
        ICoreWriter(CORE_WRITER_PRECOMPILE_ADDRESS).sendRawAction(data);
    }

    /**
     * @notice Get the balance of the specified ERC20 for `account` on HyperCore.
     * @param account The address of the account to get the balance of
     * @param token The token to get the balance of
     * @return balance The balance of the specified ERC20 for `account` on HyperCore
     */
    function spotBalance(address account, uint64 token) internal view returns (uint64 balance) {
        (bool success, bytes memory result) = SPOT_BALANCE_PRECOMPILE_ADDRESS.staticcall(abi.encode(account, token));
        if (!success) revert SpotBalancePrecompileCallFailed();
        SpotBalance memory _spotBalance = abi.decode(result, (SpotBalance));
        return _spotBalance.total;
    }

    /**
     * @notice Checks if the user exists / has been activated on HyperCore.
     * @param user The address of the user to check if they exist on HyperCore
     * @return exists True if the user exists on HyperCore, false otherwise
     */
    function coreUserExists(address user) internal view returns (bool) {
        (bool success, bytes memory result) = CORE_USER_EXISTS_PRECOMPILE_ADDRESS.staticcall(abi.encode(user));
        if (!success) revert CoreUserExistsPrecompileCallFailed();
        CoreUserExists memory _coreUserExists = abi.decode(result, (CoreUserExists));
        return _coreUserExists.exists;
    }

    /**
     * @notice Get the spot price of the specified asset on HyperCore.
     * @param index The asset index to get the spot price of
     * @return spotPx The spot price of the specified asset on HyperCore scaled by 1e8
     */
    function spotPx(uint32 index) internal view returns (uint64) {
        (bool success, bytes memory result) = SPOT_PX_PRECOMPILE_ADDRESS.staticcall(abi.encode(index));
        if (!success) revert SpotPxPrecompileCallFailed();
        return abi.decode(result, (uint64));
    }

    /**
     * @notice Get the info of the specified token on HyperCore.
     * @param erc20CoreIndex The token to get the info of
     * @return tokenInfo The info of the specified token on HyperCore
     */
    function tokenInfo(uint32 erc20CoreIndex) internal view returns (TokenInfo memory) {
        (bool success, bytes memory result) = TOKEN_INFO_PRECOMPILE_ADDRESS.staticcall(abi.encode(erc20CoreIndex));
        if (!success) revert TokenInfoPrecompileCallFailed();
        TokenInfo memory _tokenInfo = abi.decode(result, (TokenInfo));
        return _tokenInfo;
    }

    /**
     * @notice Whether the current chain is HyperEVM (mainnet or testnet), and therefore whether the HyperCore
     *         precompiles and CoreWriter this library reads and writes actually exist.
     * @return True on HyperEVM mainnet or testnet, false otherwise
     */
    function isHyperEVMChain() internal view returns (bool) {
        return block.chainid == HYPEREVM_CHAIN_ID || block.chainid == HYPEREVM_TESTNET_CHAIN_ID;
    }

    /**
     * @notice The Core index of native HYPE on the current chain.
     * @dev Differs between mainnet and testnet, so it cannot be a plain constant at the call site. Reverts off
     *      HyperEVM rather than defaulting, since the index has no meaning there.
     * @return The HyperCore index id of native HYPE
     */
    function hypeCoreIndex() internal view returns (uint32) {
        if (block.chainid == HYPEREVM_CHAIN_ID) return HYPE_CORE_INDEX;
        if (block.chainid == HYPEREVM_TESTNET_CHAIN_ID) return HYPE_CORE_INDEX_TESTNET;
        revert UnsupportedChain();
    }

    /**
     * @notice Circle's USDC CoreDepositWallet on the current chain.
     * @dev Differs between mainnet and testnet; the mainnet address has no code on testnet, so using it there
     *      would revert every USDC bridge and account activation. Reverts off HyperEVM rather than defaulting.
     * @return The CoreDepositWallet to approve and deposit USDC through
     */
    function usdcCoreDepositWallet() internal view returns (ICoreDepositWallet) {
        if (block.chainid == HYPEREVM_CHAIN_ID) return ICoreDepositWallet(USDC_CORE_DEPOSIT_WALLET_ADDRESS);
        if (block.chainid == HYPEREVM_TESTNET_CHAIN_ID)
            return ICoreDepositWallet(USDC_CORE_DEPOSIT_WALLET_ADDRESS_TESTNET);
        revert UnsupportedChain();
    }

    /**
     * @notice Checks if an amount is safe to bridge from HyperEVM to HyperCore
     * @dev Verifies that the asset bridge has sufficient balance to cover the amount plus a buffer
     * @param erc20CoreIndex The HyperCore index id of the token
     * @param coreAmount The amount that the bridging should result in on HyperCore
     * @param coreBufferAmount The minimum buffer amount that should remain on HyperCore after bridging
     * @return True if the bridge has enough balance to safely bridge the amount, false otherwise
     */
    function isCoreAmountSafeToBridge(
        uint64 erc20CoreIndex,
        uint64 coreAmount,
        uint64 coreBufferAmount
    ) internal view returns (bool) {
        // A predicate answers rather than reverts: an unbridgeable token is simply not safe to bridge, so the fill
        // path keeps its HyperEVM fallback instead of failing.
        (address systemAddress, bool bridgeable) = tryToSystemAddress(erc20CoreIndex);
        if (!bridgeable) return false;

        // Return true if currentBridgeBalance >= coreAmount + coreBufferAmount
        return spotBalance(systemAddress, erc20CoreIndex) >= coreAmount + coreBufferAmount;
    }

    /**
     * @notice Resolves a core index id to its system address, the bridge account shared by both chains. On HyperEVM,
     *         a transfer to it credits the sender's spot balance on HyperCore; on HyperCore, a spot send to it
     *         credits the sender's balance on HyperEVM.
     * @dev Reverts if the token is not bridgeable, since a send to such an address would strand the funds. For a
     *      non-reverting answer, use `tryToSystemAddress`.
     * @param erc20CoreIndex The core token index id to convert
     * @return The token's system address, valid as a destination on either chain
     */
    function toSystemAddress(uint64 erc20CoreIndex) internal view returns (address) {
        (address systemAddress, bool bridgeable) = tryToSystemAddress(erc20CoreIndex);
        if (!bridgeable) revert TokenNotBridgeable(erc20CoreIndex);
        return systemAddress;
    }

    /**
     * @notice `toSystemAddress` that reports bridgeability instead of reverting on it.
     * @dev Native HYPE uses a fixed system address and is always bridgeable; every other token derives one from
     *      its Core index and is bridgeable only if linked to a HyperEVM contract. Still reverts if the tokenInfo
     *      precompile call itself fails, like every other precompile read in this library.
     * @param erc20CoreIndex The core token index id to convert
     * @return systemAddress The token's system address, valid as a destination on either chain
     * @return bridgeable False if a send to `systemAddress` would not be credited on the other side
     */
    function tryToSystemAddress(uint64 erc20CoreIndex) internal view returns (address systemAddress, bool bridgeable) {
        // A uint64 above the uint32 domain can never equal the uint32 HYPE index, so no range check is needed
        if (erc20CoreIndex == hypeCoreIndex()) return (HYPE_SYSTEM_ADDRESS, true);
        systemAddress = address(uint160(BASE_ASSET_BRIDGE_ADDRESS_UINT256 + erc20CoreIndex));
        // Only linked tokens convert between Core and EVM (docs: "HyperCore <> HyperEVM transfers"), and
        // linkage resolves via tokenInfo, declared `tokenInfo(uint32)` in canonical L1Read.sol — an id
        // beyond that domain (spotBalance's uint64 also carries encoded outcome asset ids) can't be resolved.
        bridgeable = erc20CoreIndex <= type(uint32).max && tokenInfo(uint32(erc20CoreIndex)).evmContract != address(0);
    }

    /**
     * @notice Checks whether an address is shaped like a system address: HYPE's fixed one, or the asset bridge
     *         prefix carrying a core index id in its low 8 bytes.
     * @dev The inverse of `tryToSystemAddress` over the whole uint64 id domain, with no precompile read: it says
     *      nothing about whether a token exists at that index or is bridgeable.
     * @param account The address to check
     * @return True if `account` is a system address for some core index id, false otherwise
     */
    function isSystemAddress(address account) internal pure returns (bool) {
        return account == HYPE_SYSTEM_ADDRESS || uint160(account) >> 64 == BASE_ASSET_BRIDGE_ADDRESS_UINT256 >> 64;
    }

    /**
     * @notice Returns an amount to send on HyperEVM to receive AT LEAST the minimumCoreReceiveAmount on HyperCore
     * @param minimumCoreReceiveAmount The minimum amount desired to receive on HyperCore
     * @param decimalDiff The decimal difference of evmDecimals - coreDecimals
     * @return amountEVMToSend The amount to send on HyperEVM to receive at least minimumCoreReceiveAmount on HyperCore
     * @return amountCoreToReceive The amount that will be received on core if the amountEVMToSend is sent from HyperEVM
     */
    function minimumCoreReceiveAmountToAmounts(
        uint64 minimumCoreReceiveAmount,
        int8 decimalDiff
    ) internal pure returns (uint256 amountEVMToSend, uint64 amountCoreToReceive) {
        if (decimalDiff == 0) {
            // Same decimals between HyperEVM and HyperCore
            amountEVMToSend = uint256(minimumCoreReceiveAmount);
            amountCoreToReceive = minimumCoreReceiveAmount;
        } else if (decimalDiff > 0) {
            // EVM token has more decimals than Core
            // Scale up to represent the same value in higher-precision EVM units
            amountEVMToSend = uint256(minimumCoreReceiveAmount) * (10 ** uint8(decimalDiff));
            amountCoreToReceive = minimumCoreReceiveAmount;
        } else {
            // Core token has more decimals than EVM
            // Scale down, rounding UP to avoid shortfall on Core
            uint256 scaleDivisor = 10 ** uint8(-decimalDiff);
            amountEVMToSend = (uint256(minimumCoreReceiveAmount) + scaleDivisor - 1) / scaleDivisor; // ceil division
            amountCoreToReceive = SafeCast.toUint64(amountEVMToSend * scaleDivisor);
        }
    }

    /**
     * @notice Converts a maximum EVM amount to send into an EVM amount to send to avoid loss to dust,
     * @notice and the corresponding amount that will be received on Core.
     * @param maximumEVMSendAmount The maximum amount to send on HyperEVM
     * @param decimalDiff The decimal difference of evmDecimals - coreDecimals
     * @return amountEVMToSend The amount to send on HyperEVM
     * @return amountCoreToReceive The amount that will be received on HyperCore if the amountEVMToSend is sent
     */
    function maximumEVMSendAmountToAmounts(
        uint256 maximumEVMSendAmount,
        int8 decimalDiff
    ) internal pure returns (uint256 amountEVMToSend, uint64 amountCoreToReceive) {
        uint256 amountCoreToReceive256;

        /// @dev HyperLiquid decimal conversion: Scale EVM (u256,evmDecimals) -> Core (u64,coreDecimals)
        if (decimalDiff == 0) {
            amountEVMToSend = maximumEVMSendAmount;
            amountCoreToReceive256 = amountEVMToSend;
        } else if (decimalDiff > 0) {
            // EVM token has more decimals than Core
            uint256 scale = 10 ** uint8(decimalDiff);
            amountEVMToSend = maximumEVMSendAmount - (maximumEVMSendAmount % scale); // Safe: dustAmount = maximumEVMSendAmount % scale, so dust <= maximumEVMSendAmount
            amountCoreToReceive256 = amountEVMToSend / scale;
        } else {
            // Core token has more decimals than EVM
            uint256 scale = 10 ** uint8(-1 * decimalDiff);
            amountEVMToSend = maximumEVMSendAmount;
            amountCoreToReceive256 = amountEVMToSend * scale;
        }

        amountCoreToReceive = SafeCast.toUint64(amountCoreToReceive256);
    }

    function convertCoreDecimalsSimple(
        uint64 amountDecimalsFrom,
        uint8 decimalsFrom,
        uint8 decimalsTo
    ) internal pure returns (uint64) {
        if (decimalsFrom == decimalsTo) {
            return amountDecimalsFrom;
        } else if (decimalsFrom < decimalsTo) {
            return SafeCast.toUint64(amountDecimalsFrom * 10 ** (decimalsTo - decimalsFrom));
        } else {
            // round down
            return uint64(amountDecimalsFrom / 10 ** (decimalsFrom - decimalsTo));
        }
    }

    /**
     * @notice Builds a CoreTokenInfo struct by fetching token info from HyperCore and computing derived values.
     * @param coreIndex The index of the token on HyperCore.
     * @param canBeUsedForAccountActivation Whether this token can be used to pay for account activation.
     * @param accountActivationFeeCore The account activation fee in Core units.
     * @param bridgeSafetyBufferCore Bridge buffer for checking safety of bridging evm -> core. In core units.
     * @return coreTokenInfo The constructed CoreTokenInfo struct.
     */
    function buildCoreTokenInfo(
        uint32 coreIndex,
        bool canBeUsedForAccountActivation,
        uint64 accountActivationFeeCore,
        uint64 bridgeSafetyBufferCore
    ) internal view returns (CoreTokenInfo memory coreTokenInfo) {
        TokenInfo memory _tokenInfo = tokenInfo(coreIndex);
        (uint256 accountActivationFeeEVM, ) = minimumCoreReceiveAmountToAmounts(
            accountActivationFeeCore,
            _tokenInfo.evmExtraWeiDecimals
        );

        coreTokenInfo = CoreTokenInfo({
            tokenInfo: _tokenInfo,
            coreIndex: uint64(coreIndex),
            canBeUsedForAccountActivation: canBeUsedForAccountActivation,
            accountActivationFeeEVM: accountActivationFeeEVM,
            accountActivationFeeCore: accountActivationFeeCore,
            bridgeSafetyBufferCore: bridgeSafetyBufferCore
        });
    }
}

// Info about the token on HyperCore.
struct CoreTokenInfo {
    // The token info on HyperCore.
    HyperCoreLib.TokenInfo tokenInfo;
    // The HyperCore index id of the token.
    uint64 coreIndex;
    // Whether the token can be used for account activation fee.
    bool canBeUsedForAccountActivation;
    // The account activation fee for the token.
    uint256 accountActivationFeeEVM;
    // The account activation fee for the token on Core.
    uint64 accountActivationFeeCore;
    // Bridge buffer to use when checking safety of bridging evm -> core. In core units
    uint64 bridgeSafetyBufferCore;
}
