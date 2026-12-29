// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.0;

import { IERC20 } from "@openzeppelin/contracts-v4/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts-v4/token/ERC20/utils/SafeERC20.sol";
import { IERC20Permit } from "@openzeppelin/contracts-v4/token/ERC20/extensions/IERC20Permit.sol";
import { Address } from "@openzeppelin/contracts-v4/utils/Address.sol";
import { MultiCaller } from "contracts/external/uma/core/contracts/common/implementation/MultiCaller.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts-v4/security/ReentrancyGuard.sol";
import { SignatureChecker } from "@openzeppelin/contracts-v4/utils/cryptography/SignatureChecker.sol";
import { EIP712 } from "@openzeppelin/contracts-v4/utils/cryptography/EIP712.sol";
import { V3SpokePoolInterface } from "../interfaces/V3SpokePoolInterface.sol";
import { IERC20Auth, IERC20AuthBytes } from "../external/interfaces/IERC20Auth.sol";
import { WETH9Interface } from "../external/interfaces/WETH9Interface.sol";
import { IPermit2 } from "../external/interfaces/IPermit2.sol";
import { PeripherySigningLib } from "../libraries/PeripherySigningLib.sol";
import { SpokePoolPeripheryInterface } from "../interfaces/SpokePoolPeripheryInterface.sol";
import { AddressToBytes32 } from "../libraries/AddressConverters.sol";
import { SafeTransferERC20 } from "../libraries/SafeTransferERC20.sol";
import { ERC6492SignatureHandler } from "./ERC6492SignatureHandler.sol";

/**
 * @title SwapProxy
 * @notice A dedicated proxy contract that isolates swap execution to mitigate frontrunning vulnerabilities.
 * The SpokePoolPeriphery transfers tokens to this contract, which performs the swap and returns tokens back to the periphery.
 *
 * @dev This contract is a stateless utility with no per-user accounting or admin rescue. Tokens delivered to it
 * are expected to be consumed in the same transaction; any balances left on the contract can be claimed by any
 * caller.
 * @custom:security-contact bugs@across.to
 */
contract SwapProxy is ReentrancyGuard, SafeTransferERC20 {
    // `using` is restricted to `forceApprove`; `safeTransfer` goes through the `_safeTransfer` hook so
    // chain-specific variants (Tron) can override transfer semantics in one place.
    using { SafeERC20.forceApprove } for IERC20;
    using Address for address;

    // Canonical Permit2 contract address
    IPermit2 public immutable permit2;

    // EIP 1271 magic bytes indicating a valid signature.
    bytes4 private constant EIP1271_VALID_SIGNATURE = 0x1626ba7e;

    // EIP 1271 bytes indicating an invalid signature.
    bytes4 private constant EIP1271_INVALID_SIGNATURE = 0xffffffff;

    // Mapping from (token, spender) to nonce for Permit2 operations
    mapping(address => mapping(address => uint48)) private permit2Nonces;

    // Slot for checking whether this contract is expecting a callback from permit2. Used to confirm whether it should return a valid signature response.
    bool private expectingPermit2Callback;

    // Errors
    error SwapFailed();
    error UnsupportedTransferType();
    error InvalidExchange();

    /**
     * @notice Constructs a new SwapProxy.
     * @param _permit2 Address of the canonical permit2 contract.
     */
    constructor(address _permit2) {
        permit2 = IPermit2(_permit2);
    }

    /**
     * @notice Executes a swap on the given exchange with the provided calldata.
     * @param inputToken The token to swap from
     * @param outputToken The token to swap to
     * @param inputAmount The amount of input tokens to swap
     * @param exchange The exchange to perform the swap
     * @param transferType The method of transferring tokens to the exchange
     * @param routerCalldata The calldata to execute on the exchange
     * @return outputAmount The actual amount of output tokens received from the swap
     */
    function performSwap(
        address inputToken,
        address outputToken,
        uint256 inputAmount,
        address exchange,
        SpokePoolPeripheryInterface.TransferType transferType,
        bytes calldata routerCalldata
    ) external nonReentrant returns (uint256 outputAmount) {
        // Prevent nonce invalidation attack by disallowing exchange to be the permit2 address
        if (exchange == address(permit2)) revert InvalidExchange();
        _validateExchange(exchange);

        // We'll return the final balance of output tokens

        // The exchange will either receive funds from this contract via:
        // 1. A direct approval to spend funds on this contract (TransferType.Approval),
        // 2. A direct transfer of funds to the exchange (TransferType.Transfer), or
        // 3. A permit2 approval (TransferType.Permit2Approval)
        if (transferType == SpokePoolPeripheryInterface.TransferType.Approval) {
            IERC20(inputToken).forceApprove(exchange, inputAmount);
        } else if (transferType == SpokePoolPeripheryInterface.TransferType.Transfer) {
            _safeTransfer(inputToken, exchange, inputAmount);
        } else if (transferType == SpokePoolPeripheryInterface.TransferType.Permit2Approval) {
            IERC20(inputToken).forceApprove(address(permit2), inputAmount);
            expectingPermit2Callback = true;
            permit2.permit(
                address(this), // owner
                IPermit2.PermitSingle({
                    details: IPermit2.PermitDetails({
                        token: inputToken,
                        amount: uint160(inputAmount),
                        expiration: uint48(block.timestamp),
                        nonce: permit2Nonces[inputToken][exchange]++
                    }),
                    spender: exchange,
                    sigDeadline: block.timestamp
                }), // permitSingle
                "" // signature is unused. The only verification for a valid signature is if we are at this code block.
            );
            expectingPermit2Callback = false;
        } else {
            revert UnsupportedTransferType();
        }

        // Execute the swap
        (bool success, ) = exchange.call(routerCalldata);
        if (!success) revert SwapFailed();

        // Get the final output token balance
        uint256 outputBalance = IERC20(outputToken).balanceOf(address(this));

        // Transfer all output tokens back to the periphery
        _safeTransfer(outputToken, msg.sender, outputBalance);

        // Return the net amount received from the swap
        return outputBalance;
    }

    /**
     * @notice Hook run before the swap touches the exchange. No-op by default.
     * @dev Chain-specific variants override this to revert on exchanges that would let an arbitrary caller change
     * persistent state of this proxy's own account, e.g. a registry that lets `msg.sender` divert its own inbound
     * transfers, which would make every later swap's output silently never arrive.
     */
    function _validateExchange(address exchange) internal view virtual {} // solhint-disable-line no-empty-blocks

    /**
     * @notice Verifies that the signer is the owner of the signing contract.
     * @dev This function is called by Permit2 during the permit process
     * and we need to return a valid signature result to allow permit2 to succeed.
     */
    function isValidSignature(bytes32, bytes calldata) external view returns (bytes4 magicBytes) {
        magicBytes = (msg.sender == address(permit2) && expectingPermit2Callback)
            ? EIP1271_VALID_SIGNATURE
            : EIP1271_INVALID_SIGNATURE;
    }
}

/**
 * @title SpokePoolPeriphery
 * @notice Contract for performing more complex interactions with an Across spoke pool deployment.
 * @dev note: Token transfers here and in SwapProxy that fail the return-value check revert with the
 * OZ v5 error `SafeERC20FailedOperation`, not the OZ v4 string (see `SafeTransferERC20`).
 * @custom:security-contact bugs@across.to
 */
contract SpokePoolPeriphery is
    SpokePoolPeripheryInterface,
    ReentrancyGuard,
    MultiCaller,
    EIP712,
    ERC6492SignatureHandler,
    SafeTransferERC20
{
    // `using` is restricted to `forceApprove`/`safeTransferFrom`; `safeTransfer` goes through the
    // `_safeTransfer` hook so chain-specific variants (Tron) can override transfer semantics in one place.
    using { SafeERC20.forceApprove, SafeERC20.safeTransferFrom } for IERC20;
    using Address for address;
    using AddressToBytes32 for address;

    // Canonical Permit2 contract address.
    IPermit2 public immutable permit2;

    // Swap proxy used for isolating all swap operations
    SwapProxy public immutable swapProxy;

    // Mapping from user address to their current nonce
    mapping(address => uint256) private _permitNonces;

    // Witness identifiers for the bridge and swap functions. Used to ensure collisions can't happen.
    bytes32 public constant BRIDGE_AND_SWAP_WITNESS_IDENTIFIER = keccak256("BridgeAndSwapWitness");
    bytes32 public constant BRIDGE_WITNESS_IDENTIFIER = keccak256("BridgeWitness");

    bytes32 public constant PERMIT_NONCE_IDENTIFIER = keccak256("PermitNonce");
    bytes32 public constant PERMIT2_NONCE_IDENTIFIER = keccak256("Permit2Nonce");
    bytes32 public constant AUTHORIZATION_NONCE_IDENTIFIER = keccak256("AuthorizationNonce");
    bytes32 public constant DEPOSIT_NONCE_IDENTIFIER = keccak256("DepositNonce");

    // One year in seconds, matching SpokePool.MAX_EXCLUSIVITY_PERIOD_SECONDS. `quoteTimestamp` and `fillDeadline`
    // at or below this threshold are relative offsets, not absolute timestamps; no real timestamp is this small.
    // They run in opposite directions: `quoteTimestamp` is subtracted (it prices existing HubPool state),
    // `fillDeadline` is added (it is necessarily in the future).
    uint32 public constant MAX_RELATIVE_TIME_SECONDS = 31_536_000;

    event SwapBeforeBridge(
        address exchange,
        bytes exchangeCalldata,
        address indexed swapToken,
        address indexed acrossInputToken,
        uint256 swapTokenAmount,
        uint256 acrossInputAmount,
        bytes32 indexed acrossOutputToken,
        uint256 acrossOutputAmount
    );

    /****************************************
     *                ERRORS                *
     ****************************************/
    error MinimumExpectedInputAmount();
    error InvalidMsgValue();
    error InvalidMinExpectedInputAmount();
    error InvalidNonce();
    error SignatureExpired();

    /**
     * @notice Construct a new Periphery contract.
     * @param _permit2 Address of the canonical permit2 contract.
     * @param _multicall3 Address of the canonical Multicall3 singleton used to route ERC-6492
     * prepare/deploy calls (see ERC6492SignatureHandler).
     */
    constructor(
        IPermit2 _permit2,
        address _multicall3
    ) EIP712("ACROSS-PERIPHERY", "1.0.0") ERC6492SignatureHandler(_multicall3) {
        require(address(_permit2) != address(0), "Permit2 cannot be zero address");
        require(_isContract(address(_permit2)), "Permit2 must be a contract");
        permit2 = _permit2;

        // Deploy the swap proxy with reference to the permit2 address
        swapProxy = _deploySwapProxy(address(_permit2));
    }

    /// @dev Deploys the SwapProxy used to isolate swap execution. Virtual so chain-specific variants
    ///      (Tron) can substitute a SwapProxy variant with different transfer semantics.
    function _deploySwapProxy(address _permit2) internal virtual returns (SwapProxy) {
        return new SwapProxy(_permit2);
    }

    /**
     * @inheritdoc SpokePoolPeripheryInterface
     */
    function depositNative(
        address spokePool,
        address depositor,
        bytes32 recipient,
        address inputToken,
        uint256 inputAmount,
        bytes32 outputToken,
        uint256 outputAmount,
        uint256 destinationChainId,
        bytes32 exclusiveRelayer,
        uint32 quoteTimestamp,
        uint32 fillDeadline,
        uint32 exclusivityParameter,
        bytes memory message
    ) external payable override nonReentrant {
        // A value call to an address without code succeeds vacuously, which would send the caller's
        // native tokens to that address without creating a deposit. Revert instead, as documented
        // in SpokePoolPeripheryInterface.
        require(_isContract(spokePool), "SpokePool must be a contract");
        V3SpokePoolInterface(spokePool).deposit{ value: msg.value }(
            depositor.toBytes32(),
            recipient,
            inputToken.toBytes32(),
            outputToken,
            inputAmount,
            outputAmount,
            destinationChainId,
            exclusiveRelayer,
            _resolveQuoteTimestamp(quoteTimestamp),
            _resolveFillDeadline(fillDeadline),
            exclusivityParameter,
            message
        );
    }

    /**
     * @inheritdoc SpokePoolPeripheryInterface
     * @dev Revert case: When enableProportionalAdjustment is true, the calculation
     * depositData.outputAmount * returnAmount may overflow if the product exceeds 2^256-1,
     * causing immediate transaction revert even when the final division result would fit.
     * This case should be extremely rare as both values would need to be > 1e18 * 1e18.
     * Users will only see a generic failure without explanatory error message.
     * @dev Does not support native tokens as swap output. Only ERC20 tokens can be deposited via this function.
     * @dev Requires a zero nonce to prevent accidental nonce repeats causing loss of funds.
     */
    function swapAndBridge(SwapAndDepositData calldata swapAndDepositData) external payable override nonReentrant {
        // If a user performs a swapAndBridge with the swap token as the native token, wrap the value and treat the rest of transaction
        // as though the user deposited a wrapped native token.
        if (msg.value != 0) {
            if (msg.value != swapAndDepositData.swapTokenAmount) revert InvalidMsgValue();
            // Assume swapToken implements WETH9 interface if sending value
            WETH9Interface(swapAndDepositData.swapToken).deposit{ value: msg.value }();
        } else {
            // Transfer ERC20 tokens from sender to this contract
            IERC20(swapAndDepositData.swapToken).safeTransferFrom(
                msg.sender,
                address(this),
                swapAndDepositData.swapTokenAmount
            );
        }

        // Require the nonce to be zero to force regular deposit, so nonces can never be reused.
        if (swapAndDepositData.nonce != 0) revert InvalidNonce();

        // DEPOSIT_NONCE_IDENTIFIER isn't technically needed (since it will be unused in the inner function),
        // but it's here for consistency.
        _swapAndBridge(swapAndDepositData, DEPOSIT_NONCE_IDENTIFIER, msg.sender);
    }

    /**
     * @inheritdoc SpokePoolPeripheryInterface
     * @dev Revert case: When enableProportionalAdjustment is true, the calculation
     * depositData.outputAmount * returnAmount may overflow if the product exceeds 2^256-1,
     * causing immediate transaction revert even when the final division result would fit.
     * This case should be extremely rare as both values would need to be > 1e18 * 1e18.
     * Users will only see a generic failure without explanatory error message.
     * @dev Does not support native tokens as swap output. Only ERC20 tokens can be deposited via this function.
     */
    function swapAndBridgeWithPermit(
        address signatureOwner,
        SwapAndDepositData calldata swapAndDepositData,
        uint256 deadline,
        bytes calldata permitSignature,
        bytes calldata swapAndDepositDataSignature
    ) external override nonReentrant {
        _requireSignatureNotExpired(deadline);
        (bytes32 r, bytes32 s, uint8 v) = PeripherySigningLib.deserializeSignature(permitSignature);
        // Load variables used in this function onto the stack.
        address _swapToken = swapAndDepositData.swapToken;
        uint256 _swapTokenAmount = swapAndDepositData.swapTokenAmount;
        uint256 _submissionFeeAmount = swapAndDepositData.submissionFees.amount;
        address _submissionFeeRecipient = swapAndDepositData.submissionFees.recipient;
        uint256 _pullAmount = _submissionFeeAmount + _swapTokenAmount;

        // For permit transactions, we wrap the call in a try/catch block so that the transaction will continue even if the call to
        // permit fails. For example, this may be useful if the permit signature, which can be redeemed by anyone, is executed by somebody
        // other than this contract.
        try IERC20Permit(_swapToken).permit(signatureOwner, address(this), _pullAmount, deadline, v, r, s) {} catch {}
        IERC20(_swapToken).safeTransferFrom(signatureOwner, address(this), _pullAmount);
        _paySubmissionFees(_swapToken, _submissionFeeRecipient, _submissionFeeAmount);
        // Verify and increment nonce to prevent replay attacks.
        _validateAndIncrementNonce(signatureOwner, swapAndDepositData.nonce);
        // Verify that the signatureOwner signed the input swapAndDepositData.
        _validateSignature(
            signatureOwner,
            PeripherySigningLib.hashSignedSwapAndDepositData(swapAndDepositData, deadline),
            swapAndDepositDataSignature
        );
        _swapAndBridge(swapAndDepositData, PERMIT_NONCE_IDENTIFIER, signatureOwner);
    }

    /**
     * @inheritdoc SpokePoolPeripheryInterface
     * @dev Revert case: When enableProportionalAdjustment is true, the calculation
     * depositData.outputAmount * returnAmount may overflow if the product exceeds 2^256-1,
     * causing immediate transaction revert even when the final division result would fit.
     * This case should be extremely rare as both values would need to be > 1e18 * 1e18.
     * Users will only see a generic failure without explanatory error message.
     * @dev Does not support native tokens as swap output. Only ERC20 tokens can be deposited via this function.
     * @dev Permit2 verifies both EOA (ECDSA) and contract (EIP-1271) signatures. The signature may be
     * ERC-6492 wrapped to additionally support counterfactual (not-yet-deployed) contract wallets; see
     * `_handleERC6492Signature`.
     */
    function swapAndBridgeWithPermit2(
        address signatureOwner,
        SwapAndDepositData calldata swapAndDepositData,
        IPermit2.PermitTransferFrom calldata permit,
        bytes calldata signature
    ) external override nonReentrant {
        // Require permit nonce and depositData nonce to be the same, so we can guarantee the depositId is not reused.
        if (permit.nonce != swapAndDepositData.nonce) revert InvalidNonce();
        bytes32 witness = PeripherySigningLib.hashSwapAndDepositData(swapAndDepositData);
        uint256 _submissionFeeAmount = swapAndDepositData.submissionFees.amount;
        IPermit2.SignatureTransferDetails memory transferDetails = IPermit2.SignatureTransferDetails({
            to: address(this),
            requestedAmount: swapAndDepositData.swapTokenAmount + _submissionFeeAmount
        });

        // If the signature is ERC-6492 wrapped, deploy the (counterfactual) signer first and unwrap to
        // the inner signature. Permit2 remains the verifier; we only ensure the signer has code.
        bytes memory innerSignature = _handleERC6492Signature(signature);
        permit2.permitWitnessTransferFrom(
            permit,
            transferDetails,
            signatureOwner,
            witness,
            PeripherySigningLib.EIP712_SWAP_AND_DEPOSIT_TYPE_STRING,
            innerSignature
        );
        _paySubmissionFees(
            swapAndDepositData.swapToken,
            swapAndDepositData.submissionFees.recipient,
            _submissionFeeAmount
        );
        _swapAndBridge(swapAndDepositData, PERMIT2_NONCE_IDENTIFIER, signatureOwner);
    }

    /**
     * @inheritdoc SpokePoolPeripheryInterface
     * @dev Revert case: When enableProportionalAdjustment is true, the calculation
     * depositData.outputAmount * returnAmount may overflow if the product exceeds 2^256-1,
     * causing immediate transaction revert even when the final division result would fit.
     * This case should be extremely rare as both values would need to be > 1e18 * 1e18.
     * Users will only see a generic failure without explanatory error message.
     * @dev Does not support native tokens as swap output. Only ERC20 tokens can be deposited via this function.
     */
    function swapAndBridgeWithAuthorization(
        address signatureOwner,
        SwapAndDepositData calldata swapAndDepositData,
        uint256 validAfter,
        uint256 validBefore,
        bytes calldata receiveWithAuthSignature
    ) external override nonReentrant {
        bytes32 witness = getERC3009SwapAndBridgeWitness(swapAndDepositData);
        (bytes32 r, bytes32 s, uint8 v) = PeripherySigningLib.deserializeSignature(receiveWithAuthSignature);
        // While any contract can vacuously implement `receiveWithAuthorization` (or just have a fallback),
        // if tokens were not sent to this contract, by this call to swapData.swapToken, this function will revert
        // when attempting to swap tokens it does not own.
        IERC20Auth(address(swapAndDepositData.swapToken)).receiveWithAuthorization(
            signatureOwner,
            address(this),
            swapAndDepositData.swapTokenAmount + swapAndDepositData.submissionFees.amount,
            validAfter,
            validBefore,
            witness,
            v,
            r,
            s
        );
        _finishSwapAndBridgeWithAuthorization(swapAndDepositData, witness, signatureOwner);
    }

    /**
     * @inheritdoc SpokePoolPeripheryInterface
     * @dev Mirrors `swapAndBridgeWithAuthorization` but pulls tokens via the extended EIP-3009
     * `receiveWithAuthorization(...,bytes signature)` overload, allowing both EOA (ECDSA) and
     * contract (EIP-1271) signers. The signature may be ERC-6492 wrapped to additionally support
     * counterfactual (not-yet-deployed) contract wallets; see `_handleERC6492Signature`.
     */
    function swapAndBridgeWithAuthorizationBytes(
        address signatureOwner,
        SwapAndDepositData calldata swapAndDepositData,
        uint256 validAfter,
        uint256 validBefore,
        bytes calldata receiveWithAuthSignature
    ) external override nonReentrant {
        bytes32 witness = getERC3009SwapAndBridgeWitness(swapAndDepositData);
        // If the signature is ERC-6492 wrapped, deploy the (counterfactual) signer first and unwrap to
        // the inner signature. The token remains the verifier; we only ensure the signer has code.
        bytes memory innerSignature = _handleERC6492Signature(receiveWithAuthSignature);
        IERC20AuthBytes(address(swapAndDepositData.swapToken)).receiveWithAuthorization(
            signatureOwner,
            address(this),
            swapAndDepositData.swapTokenAmount + swapAndDepositData.submissionFees.amount,
            validAfter,
            validBefore,
            witness,
            innerSignature
        );
        _finishSwapAndBridgeWithAuthorization(swapAndDepositData, witness, signatureOwner);
    }

    /**
     * @notice Shared tail logic for swapAndBridgeWithAuthorization* entry points after the token
     * pull has succeeded. Pays submission fees and dispatches the swap+bridge using the witness as
     * the ERC-3009 nonce.
     */
    function _finishSwapAndBridgeWithAuthorization(
        SwapAndDepositData calldata swapAndDepositData,
        bytes32 witness,
        address signatureOwner
    ) private {
        _paySubmissionFees(
            swapAndDepositData.swapToken,
            swapAndDepositData.submissionFees.recipient,
            swapAndDepositData.submissionFees.amount
        );

        // Note: No need to validate our internal nonce for receiveWithAuthorization
        // as EIP-3009 has its own nonce mechanism that prevents replay attacks.
        // We use the witness (which serves as the ERC-3009 nonce) as the deposit nonce.
        SwapAndDepositData memory modifiedData = swapAndDepositData;
        modifiedData.nonce = uint256(witness);
        _swapAndBridge(modifiedData, AUTHORIZATION_NONCE_IDENTIFIER, signatureOwner);
    }

    /**
     * @inheritdoc SpokePoolPeripheryInterface
     */
    function depositWithPermit(
        address signatureOwner,
        DepositData calldata depositData,
        uint256 deadline,
        bytes calldata permitSignature,
        bytes calldata depositDataSignature
    ) external override nonReentrant {
        _requireSignatureNotExpired(deadline);
        (bytes32 r, bytes32 s, uint8 v) = PeripherySigningLib.deserializeSignature(permitSignature);
        // Load variables used in this function onto the stack.
        address _inputToken = depositData.baseDepositData.inputToken;
        uint256 _inputAmount = depositData.inputAmount;
        uint256 _submissionFeeAmount = depositData.submissionFees.amount;
        address _submissionFeeRecipient = depositData.submissionFees.recipient;
        uint256 _pullAmount = _submissionFeeAmount + _inputAmount;

        // For permit transactions, we wrap the call in a try/catch block so that the transaction will continue even if the call to
        // permit fails. For example, this may be useful if the permit signature, which can be redeemed by anyone, is executed by somebody
        // other than this contract.
        try IERC20Permit(_inputToken).permit(signatureOwner, address(this), _pullAmount, deadline, v, r, s) {} catch {}
        IERC20(_inputToken).safeTransferFrom(signatureOwner, address(this), _pullAmount);
        _paySubmissionFees(_inputToken, _submissionFeeRecipient, _submissionFeeAmount);

        // Verify and increment nonce to prevent replay attacks.
        _validateAndIncrementNonce(signatureOwner, depositData.nonce);
        // Verify that the signatureOwner signed the input depositData.
        _validateSignature(
            signatureOwner,
            PeripherySigningLib.hashSignedDepositData(depositData, deadline),
            depositDataSignature
        );
        _deposit(
            depositData.spokePool,
            depositData.baseDepositData.depositor,
            depositData.baseDepositData.recipient,
            _inputToken,
            depositData.baseDepositData.outputToken,
            _inputAmount,
            depositData.baseDepositData.outputAmount,
            depositData.baseDepositData.destinationChainId,
            depositData.baseDepositData.exclusiveRelayer,
            depositData.nonce,
            depositData.baseDepositData.quoteTimestamp,
            depositData.baseDepositData.fillDeadline,
            depositData.baseDepositData.exclusivityParameter,
            depositData.baseDepositData.message,
            PERMIT_NONCE_IDENTIFIER,
            signatureOwner
        );
    }

    /**
     * @inheritdoc SpokePoolPeripheryInterface
     * @dev Permit2 verifies both EOA (ECDSA) and contract (EIP-1271) signatures. The signature may be
     * ERC-6492 wrapped to additionally support counterfactual (not-yet-deployed) contract wallets; see
     * `_handleERC6492Signature`.
     */
    function depositWithPermit2(
        address signatureOwner,
        DepositData calldata depositData,
        IPermit2.PermitTransferFrom calldata permit,
        bytes calldata signature
    ) external override nonReentrant {
        // Require permit nonce and depositData nonce to be the same, so we can guarantee the depositId is not reused.
        if (permit.nonce != depositData.nonce) revert InvalidNonce();
        bytes32 witness = PeripherySigningLib.hashDepositData(depositData);
        uint256 _submissionFeeAmount = depositData.submissionFees.amount;
        IPermit2.SignatureTransferDetails memory transferDetails = IPermit2.SignatureTransferDetails({
            to: address(this),
            requestedAmount: depositData.inputAmount + _submissionFeeAmount
        });

        // If the signature is ERC-6492 wrapped, deploy the (counterfactual) signer first and unwrap to
        // the inner signature. Permit2 remains the verifier; we only ensure the signer has code.
        bytes memory innerSignature = _handleERC6492Signature(signature);
        permit2.permitWitnessTransferFrom(
            permit,
            transferDetails,
            signatureOwner,
            witness,
            PeripherySigningLib.EIP712_DEPOSIT_TYPE_STRING,
            innerSignature
        );
        _paySubmissionFees(
            depositData.baseDepositData.inputToken,
            depositData.submissionFees.recipient,
            _submissionFeeAmount
        );

        // User controls the nonce in permit2 flows - if 0, uses regular deposit; if non-zero, uses unsafe deposit
        _deposit(
            depositData.spokePool,
            depositData.baseDepositData.depositor,
            depositData.baseDepositData.recipient,
            depositData.baseDepositData.inputToken,
            depositData.baseDepositData.outputToken,
            depositData.inputAmount,
            depositData.baseDepositData.outputAmount,
            depositData.baseDepositData.destinationChainId,
            depositData.baseDepositData.exclusiveRelayer,
            depositData.nonce,
            depositData.baseDepositData.quoteTimestamp,
            depositData.baseDepositData.fillDeadline,
            depositData.baseDepositData.exclusivityParameter,
            depositData.baseDepositData.message,
            PERMIT2_NONCE_IDENTIFIER,
            signatureOwner
        );
    }

    /**
     * @inheritdoc SpokePoolPeripheryInterface
     */
    function depositWithAuthorization(
        address signatureOwner,
        DepositData calldata depositData,
        uint256 validAfter,
        uint256 validBefore,
        bytes calldata receiveWithAuthSignature
    ) external override nonReentrant {
        bytes32 witness = getERC3009DepositWitness(depositData);

        // Redeem the receiveWithAuthSignature.
        (bytes32 r, bytes32 s, uint8 v) = PeripherySigningLib.deserializeSignature(receiveWithAuthSignature);
        IERC20Auth(depositData.baseDepositData.inputToken).receiveWithAuthorization(
            signatureOwner,
            address(this),
            depositData.inputAmount + depositData.submissionFees.amount,
            validAfter,
            validBefore,
            witness,
            v,
            r,
            s
        );
        _finishDepositWithAuthorization(depositData, witness, signatureOwner);
    }

    /**
     * @inheritdoc SpokePoolPeripheryInterface
     * @dev Mirrors `depositWithAuthorization` but pulls tokens via the extended EIP-3009
     * `receiveWithAuthorization(...,bytes signature)` overload, allowing both EOA (ECDSA) and
     * contract (EIP-1271) signers. The signature may be ERC-6492 wrapped to additionally support
     * counterfactual (not-yet-deployed) contract wallets; see `_handleERC6492Signature`.
     */
    function depositWithAuthorizationBytes(
        address signatureOwner,
        DepositData calldata depositData,
        uint256 validAfter,
        uint256 validBefore,
        bytes calldata receiveWithAuthSignature
    ) external override nonReentrant {
        bytes32 witness = getERC3009DepositWitness(depositData);
        // If the signature is ERC-6492 wrapped, deploy the (counterfactual) signer first and unwrap to
        // the inner signature. The token remains the verifier; we only ensure the signer has code.
        bytes memory innerSignature = _handleERC6492Signature(receiveWithAuthSignature);
        IERC20AuthBytes(depositData.baseDepositData.inputToken).receiveWithAuthorization(
            signatureOwner,
            address(this),
            depositData.inputAmount + depositData.submissionFees.amount,
            validAfter,
            validBefore,
            witness,
            innerSignature
        );
        _finishDepositWithAuthorization(depositData, witness, signatureOwner);
    }

    /**
     * @notice Shared tail logic for depositWithAuthorization* entry points after the token pull has
     * succeeded. Pays submission fees and dispatches the bridge using the witness as the ERC-3009
     * nonce.
     */
    function _finishDepositWithAuthorization(
        DepositData calldata depositData,
        bytes32 witness,
        address signatureOwner
    ) private {
        _paySubmissionFees(
            depositData.baseDepositData.inputToken,
            depositData.submissionFees.recipient,
            depositData.submissionFees.amount
        );

        // Note: No need to validate our internal nonce for receiveWithAuthorization
        // as EIP-3009 has its own nonce mechanism that prevents replay attacks.
        // We use the witness (which serves as the ERC-3009 nonce) as the deposit nonce.
        _deposit(
            depositData.spokePool,
            depositData.baseDepositData.depositor,
            depositData.baseDepositData.recipient,
            depositData.baseDepositData.inputToken,
            depositData.baseDepositData.outputToken,
            depositData.inputAmount,
            depositData.baseDepositData.outputAmount,
            depositData.baseDepositData.destinationChainId,
            depositData.baseDepositData.exclusiveRelayer,
            uint256(witness),
            depositData.baseDepositData.quoteTimestamp,
            depositData.baseDepositData.fillDeadline,
            depositData.baseDepositData.exclusivityParameter,
            depositData.baseDepositData.message,
            AUTHORIZATION_NONCE_IDENTIFIER,
            signatureOwner
        );
    }

    /**
     * @notice Returns the deposit ID for a given nonce and depositor.
     * @param depositor The depositor to use for the deposit.
     * @param authorizer The authorizer for the movement of funds.
     * @param nonceIdentifier The nonce identifier to use for the deposit.
     * @param nonce The nonce to use for the deposit.
     * @param spokePool The spoke pool to use for the deposit.
     * @dev For ERC-3009 (*WithAuthorization), the nonce is the witness, which can be computed using the
     * getERC3009DepositWitness or getERC3009SwapAndBridgeWitness functions. For ERC-3009 (*WithPermit),
     * the nonce is the permit nonce.
     * @return The deposit ID for the given nonce and depositor.
     */
    function getDepositId(
        address depositor,
        address authorizer,
        bytes32 nonceIdentifier,
        uint256 nonce,
        V3SpokePoolInterface spokePool
    ) external view returns (uint256) {
        if (nonce == 0) {
            return spokePool.numberOfDeposits();
        }
        return
            spokePool.getUnsafeDepositId(
                address(this),
                depositor.toBytes32(),
                _computeDepositNonce(nonceIdentifier, authorizer, nonce)
            );
    }

    /**
     * @notice Returns the witness for a given deposit data.
     * @param depositData The deposit data to use for the witness.
     * @return The witness for the given deposit data.
     */
    function getERC3009DepositWitness(DepositData calldata depositData) public pure returns (bytes32) {
        return keccak256(abi.encodePacked(BRIDGE_WITNESS_IDENTIFIER, abi.encode(depositData)));
    }

    /**
     * @notice Returns the witness for a given swap and deposit data.
     * @param swapAndDepositData The swap and deposit data to use for the witness.
     * @return The witness for the given swap and deposit data.
     */
    function getERC3009SwapAndBridgeWitness(
        SwapAndDepositData calldata swapAndDepositData
    ) public pure returns (bytes32) {
        return keccak256(abi.encodePacked(BRIDGE_AND_SWAP_WITNESS_IDENTIFIER, abi.encode(swapAndDepositData)));
    }

    /**
     * @notice Returns the next nonce for a user.
     * @param user The user whose nonce to return.
     * @return The next nonce for the user.
     * @dev Nonce starts at 1 to avoid 0 (which triggers regular deposit) and ensure uniqueness.
     */
    function permitNonces(address user) external view returns (uint256) {
        return _permitNonces[user] + 1;
    }

    /**
     * @notice Returns the contract's EIP712 domain separator, used to sign hashed DepositData/SwapAndDepositData types.
     */
    function domainSeparator() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    /**
     * @notice Validates that the typed data hash corresponds to the input signature owner and corresponding signature.
     * @param signatureOwner The alledged signer of the input hash.
     * @param typedDataHash The EIP712 data hash to check the signature against.
     * @param signature The signature to validate.
     */
    function _validateSignature(address signatureOwner, bytes32 typedDataHash, bytes calldata signature) private view {
        if (!SignatureChecker.isValidSignatureNow(signatureOwner, _hashTypedDataV4(typedDataHash), signature)) {
            revert PeripherySigningLib.InvalidSignature();
        }
    }

    /**
     * @notice Reverts unless the signed payload is still redeemable.
     * @dev Only the ERC-2612 permit entrypoints need this. There, `permit` is called inside a try/catch, so an
     * expired permit is silently tolerated and a standing allowance still funds the pull — leaving a payload
     * with relative timestamps redeemable indefinitely. The deadline is bound into the payload signature via
     * `hashSignedDepositData`/`hashSignedSwapAndDepositData` so the submitter cannot substitute it. Permit2 and
     * ERC-3009 bind and enforce their own deadline the same way, so their entrypoints do not call this.
     * @param signatureDeadline Timestamp after which the signature is no longer valid.
     */
    function _requireSignatureNotExpired(uint256 signatureDeadline) private view {
        if (block.timestamp > signatureDeadline) revert SignatureExpired();
    }

    /**
     * @notice Validates and increments the user's nonce to prevent replay attacks.
     * @param user The user whose nonce is being validated.
     * @param providedNonce The provided nonce value.
     */
    function _validateAndIncrementNonce(address user, uint256 providedNonce) private {
        // Pre-increment nonce so it can never be 0.
        if (++_permitNonces[user] != providedNonce) {
            revert InvalidNonce();
        }
    }

    /**
     * @notice Approves the spoke pool and calls either `depositV3` or `unsafeDeposit` based on whether a nonce is provided.
     * @dev When depositNonce is 0, calls the regular deposit function. When non-zero, calls the unsafe deposit variant.
     * @param spokePool The address of the spoke pool to deposit into.
     * @param depositor The address on the origin chain which should be treated as the depositor by Across.
     * @param recipient The address on the destination chain which should receive outputAmount of outputToken.
     * @param inputToken The token to deposit on the origin chain.
     * @param outputToken The token to receive on the destination chain.
     * @param inputAmount The amount of the input token to deposit.
     * @param outputAmount The amount of the output token to receive.
     * @param destinationChainId The network ID for the destination chain.
     * @param exclusiveRelayer The optional address for an Across relayer which may fill the deposit exclusively.
     * @param depositNonce The nonce for this deposit. If 0, calls regular deposit; if non-zero, calls unsafe deposit.
     * @param quoteTimestamp The timestamp at which the relay and LP fee was calculated. If at most
     * MAX_RELATIVE_TIME_SECONDS, this is instead interpreted as an age in seconds subtracted from block.timestamp.
     * @param fillDeadline The timestamp at which the deposit must be filled before it will be refunded by Across. If
     * at most MAX_RELATIVE_TIME_SECONDS, this is instead interpreted as an offset added to block.timestamp.
     * @param exclusivityParameter The deadline or offset during which the exclusive relayer has rights to fill the deposit without contention.
     * @param message The message to execute on the destination chain.
     * @param nonceIdentifier The identifier for the nonce type (permit, permit2, or authorization).
     * @param signatureOwner The address that authorized the funds transfer.
     */
    function _deposit(
        address spokePool,
        address depositor,
        bytes32 recipient,
        address inputToken,
        bytes32 outputToken,
        uint256 inputAmount,
        uint256 outputAmount,
        uint256 destinationChainId,
        bytes32 exclusiveRelayer,
        uint256 depositNonce,
        uint32 quoteTimestamp,
        uint32 fillDeadline,
        uint32 exclusivityParameter,
        bytes memory message,
        bytes32 nonceIdentifier,
        address signatureOwner
    ) private {
        IERC20(inputToken).forceApprove(spokePool, inputAmount);
        if (depositNonce == 0) {
            V3SpokePoolInterface(spokePool).deposit(
                depositor.toBytes32(),
                recipient,
                inputToken.toBytes32(),
                outputToken,
                inputAmount,
                outputAmount,
                destinationChainId,
                exclusiveRelayer,
                _resolveQuoteTimestamp(quoteTimestamp),
                _resolveFillDeadline(fillDeadline),
                exclusivityParameter,
                message
            );
        } else {
            V3SpokePoolInterface(spokePool).unsafeDeposit(
                depositor.toBytes32(),
                recipient,
                inputToken.toBytes32(),
                outputToken,
                inputAmount,
                outputAmount,
                destinationChainId,
                exclusiveRelayer,
                _computeDepositNonce(nonceIdentifier, signatureOwner, depositNonce),
                _resolveQuoteTimestamp(quoteTimestamp),
                _resolveFillDeadline(fillDeadline),
                exclusivityParameter,
                message
            );
        }
    }

    /**
     * @notice Resolves a quoteTimestamp to absolute form, ageing relative values into the past so they name an
     * already-existing HubPool snapshot. An age of 0 prices the deposit as of the block it lands in.
     * @param quoteTimestamp An absolute unix timestamp, or an age in seconds if at most MAX_RELATIVE_TIME_SECONDS.
     * @return The absolute timestamp to forward to the spoke pool.
     */
    function _resolveQuoteTimestamp(uint32 quoteTimestamp) private view returns (uint32) {
        return quoteTimestamp <= MAX_RELATIVE_TIME_SECONDS ? uint32(block.timestamp) - quoteTimestamp : quoteTimestamp;
    }

    /**
     * @notice Resolves a fillDeadline to absolute form, projecting relative values into the future so that signed
     * deposit data keeps a full fill window regardless of when it is submitted.
     * @param fillDeadline An absolute unix timestamp, or an offset in seconds if at most MAX_RELATIVE_TIME_SECONDS.
     * @return The absolute timestamp to forward to the spoke pool.
     */
    function _resolveFillDeadline(uint32 fillDeadline) private view returns (uint32) {
        return fillDeadline <= MAX_RELATIVE_TIME_SECONDS ? uint32(block.timestamp) + fillDeadline : fillDeadline;
    }

    /**
     * @notice Computes a unique deposit nonce by hashing the nonce identifier, authorizer, and nonce.
     * @param nonceIdentifier The identifier for the nonce type (permit, permit2, or authorization).
     * @param authorizer The address that authorized the funds transfer.
     * @param nonce The nonce value.
     * @return The computed deposit nonce.
     * @dev The SpokePool hashes the nonce with the depositor and msg.sender (this contract), but since different
     * authorizers could, in theory, set the same depositor address, we need to include the authorizer in the
     * derivation. Nonce uniqueness is enforced per method by the underlying fund pulling method per funder
     * (authorizer). Once the authorizer is included in this derivation, we can guarantee that the Permit/Permit2/
     * ERC-3009 nonce reuse protection mechanism protects from colliding depositIds.
     */
    function _computeDepositNonce(
        bytes32 nonceIdentifier,
        address authorizer,
        uint256 nonce
    ) private pure returns (uint256) {
        return uint256(keccak256(abi.encodePacked(nonceIdentifier, authorizer, nonce)));
    }

    /**
     * @notice Swaps a token on the origin chain before depositing into the Across spoke pool atomically.
     * @param swapAndDepositData The parameters to use when calling both the swap on an exchange and bridging via an Across spoke pool.
     * @param nonceIdentifier The identifier for the nonce type (permit, permit2, or authorization).
     * @param signatureOwner The address that authorized the funds transfer.
     */
    function _swapAndBridge(
        SwapAndDepositData memory swapAndDepositData,
        bytes32 nonceIdentifier,
        address signatureOwner
    ) private {
        // Load variables we use multiple times onto the stack.
        IERC20 _swapToken = IERC20(swapAndDepositData.swapToken);
        IERC20 _acrossInputToken = IERC20(swapAndDepositData.depositData.inputToken);
        address _exchange = swapAndDepositData.exchange;
        uint256 _swapTokenAmount = swapAndDepositData.swapTokenAmount;

        // Transfer tokens to the swap proxy for executing the swap
        _safeTransfer(address(_swapToken), address(swapProxy), _swapTokenAmount);

        // Execute the swap via the swap proxy using the appropriate transfer type
        // This function will swap _swapToken for _acrossInputToken and return the amount of _acrossInputToken received
        uint256 returnAmount = swapProxy.performSwap(
            address(_swapToken),
            address(_acrossInputToken),
            _swapTokenAmount,
            _exchange,
            swapAndDepositData.transferType,
            swapAndDepositData.routerCalldata
        );

        // Sanity check that received amount from swap is enough to submit Across deposit with.
        if (returnAmount < swapAndDepositData.minExpectedInputTokenAmount) revert MinimumExpectedInputAmount();

        // Calculate adjusted output amount based on whether proportional adjustment is enabled
        if (swapAndDepositData.minExpectedInputTokenAmount == 0) revert InvalidMinExpectedInputAmount();
        uint256 adjustedOutputAmount;
        if (swapAndDepositData.enableProportionalAdjustment) {
            // Adjust the output amount proportionally based on the returned input amount
            adjustedOutputAmount =
                (swapAndDepositData.depositData.outputAmount * returnAmount) /
                swapAndDepositData.minExpectedInputTokenAmount;
        } else {
            // Use the fixed output amount without adjustment
            adjustedOutputAmount = swapAndDepositData.depositData.outputAmount;
        }

        emit SwapBeforeBridge(
            _exchange,
            swapAndDepositData.routerCalldata,
            address(_swapToken),
            address(_acrossInputToken),
            _swapTokenAmount,
            returnAmount,
            swapAndDepositData.depositData.outputToken,
            adjustedOutputAmount
        );

        // Deposit the swapped tokens into Across and bridge them using remainder of input params.
        _deposit(
            swapAndDepositData.spokePool,
            swapAndDepositData.depositData.depositor,
            swapAndDepositData.depositData.recipient,
            address(_acrossInputToken),
            swapAndDepositData.depositData.outputToken,
            returnAmount,
            adjustedOutputAmount,
            swapAndDepositData.depositData.destinationChainId,
            swapAndDepositData.depositData.exclusiveRelayer,
            swapAndDepositData.nonce,
            swapAndDepositData.depositData.quoteTimestamp,
            swapAndDepositData.depositData.fillDeadline,
            swapAndDepositData.depositData.exclusivityParameter,
            swapAndDepositData.depositData.message,
            nonceIdentifier,
            signatureOwner
        );
    }

    function _paySubmissionFees(address feeToken, address recipient, uint256 amount) private {
        if (amount > 0) {
            // Use msg.sender as recipient if recipient is zero address, otherwise use the specified recipient
            address feeRecipient = recipient == address(0) ? msg.sender : recipient;
            _safeTransfer(feeToken, feeRecipient, amount);
        }
    }

    /**
     * @notice Internal function to check if an address is a contract
     * @dev This is a replacement for OpenZeppelin's isContract function which is deprecated
     * @param addr The address to check
     * @return True if the address is a contract, false otherwise
     */
    function _isContract(address addr) private view returns (bool) {
        uint256 size;
        assembly {
            size := extcodesize(addr)
        }
        return size > 0;
    }
}
