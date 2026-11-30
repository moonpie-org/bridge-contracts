// SPDX-License-Identifier: MIT
pragma solidity ^0.8.22;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {ReentrancyGuardUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {IMoonPieV3} from "./interfaces/IMoonPieV3.sol";
import {IBridgeAssistV3} from "./interfaces/IBridgeAssistV3.sol";

/// @notice Fresh, single-route testnet implementation; never an in-place V2 upgrade.
/// @dev Destination msg.sender is the trusted source-commitment attestor, not a trustless proof.
///      Source deadlines do not cancel an in-flight transfer. No automatic refund exists here.
contract MoonPieV3 is Initializable, OwnableUpgradeable, ReentrancyGuardUpgradeable, IMoonPieV3 {
    using SafeERC20 for IERC20;

    address public RELAYER_ADDRESS;
    address public TREASURY_ADDRESS;
    bytes32 public routeHash;
    RouteConfig private _route;
    mapping(address => uint256) public nonces;
    mapping(bytes32 => SourceRecord) private _sourceRequests;
    mapping(bytes32 => bool) public completedSourceRequests;
    mapping(bytes32 => bool) public completedProtocolTransfers;

    error InvalidConfiguration();
    error WrongDomain();
    error InvalidIntent();
    error DeadlineExpired();
    error NonceMismatch();
    error FeeLimitExceeded();
    error SourceNetTooLow();
    error UnsupportedAssist();
    error UnexpectedTokenCredit();
    error InvalidProtocolTransaction();
    error InvalidCommitment();
    error AlreadyCompleted();
    error OnlyRelayerAllowed();
    error InsufficientDestinationCredit();

    constructor() {
        _disableInitializers();
    }

    /// @dev Pass the Bridge owner explicitly. The proxy-admin owner is separately chosen at proxy creation.
    ///      Local sourceBridge/destinationBridge may be zero and is derived from this proxy, never msg.sender.
    function initialize(address bridgeOwner, address relayer, address treasury, RouteConfig calldata config)
        external
        initializer
    {
        if (bridgeOwner == address(0) || relayer == address(0) || treasury == address(0) || bridgeOwner == relayer) {
            revert InvalidConfiguration();
        }
        __Ownable_init(bridgeOwner);
        __ReentrancyGuard_init();
        RELAYER_ADDRESS = relayer;
        TREASURY_ADDRESS = treasury;
        RouteConfig memory normalized = config;
        if (block.chainid == config.sourceChainId) {
            if (config.sourceBridge != address(0) && config.sourceBridge != address(this)) revert WrongDomain();
            normalized.sourceBridge = address(this);
        } else if (block.chainid == config.destinationChainId) {
            if (config.destinationBridge != address(0) && config.destinationBridge != address(this)) {
                revert WrongDomain();
            }
            normalized.destinationBridge = address(this);
        } else {
            revert WrongDomain();
        }
        _validateConfiguration(normalized);
        _route = normalized;
        routeHash = keccak256(abi.encode(normalized));
        _assertLocalAsset(normalized);
    }

    function _validateConfiguration(RouteConfig memory config) private pure {
        // The sole approved route. This version cannot silently expand to another token or network.
        if (
            config.routeId == bytes32(0) || config.routeVersion == 0 || config.sourceChainId != 84532
                || config.destinationChainId != 42421 || config.sourceBridge == address(0)
                || config.destinationBridge == address(0) || config.tokenDecimals != 6 || config.moonPieFeeBps != 100
                || config.assistFeeSend != 0 || config.assistFeeFulfill != 0
                || config.sourceToken != address(bytes20(hex"036cbd53842c5426634e7929541ec2318f3dcf7e"))
                || config.sourceAssist != address(bytes20(hex"10ad974526d621667dbae33e6fc92bf711f98054"))
                || config.destinationToken != address(bytes20(hex"c33741fddebea854d265db6f9707900efb0211a2"))
                || config.destinationAssist != address(bytes20(hex"ff91925108094cc5165a41e5b56e3f474a8071ea"))
        ) {
            revert InvalidConfiguration();
        }
    }

    function _assertLocalAsset(RouteConfig memory config) private view {
        bool source = block.chainid == config.sourceChainId;
        address token = source ? config.sourceToken : config.destinationToken;
        address assist = source ? config.sourceAssist : config.destinationAssist;
        if (
            token.code.length == 0 || assist.code.length == 0
                || IERC20Metadata(token).decimals() != config.tokenDecimals || IBridgeAssistV3(assist).TOKEN() != token
                || IBridgeAssistV3(assist).feeSend() != config.assistFeeSend
                || IBridgeAssistV3(assist).feeFulfill() != config.assistFeeFulfill
        ) revert UnsupportedAssist();
    }

    function getRoute() external view returns (RouteConfig memory) {
        return _route;
    }

    function getSourceRequest(bytes32 requestId) external view returns (SourceRecord memory) {
        return _sourceRequests[requestId];
    }

    function hashIntent(BridgeIntent calldata intent) public pure returns (bytes32) {
        return keccak256(abi.encode(intent));
    }

    function calculateMoonPieFee(uint256 amount) public view returns (uint256) {
        // Overflow-safe floor(amount * bps / 10000), including the full uint256 input range.
        uint256 bps = _route.moonPieFeeBps;
        return (amount / 10000) * bps + ((amount % 10000) * bps) / 10000;
    }

    function _assertIntent(BridgeIntent calldata intent) private view {
        if (
            intent.routeId != _route.routeId || intent.routeVersion != _route.routeVersion
                || intent.recipient == address(0) || intent.amount == 0 || intent.minSourceNet == 0
                || intent.minDestinationReceive == 0 || intent.minDestinationReceive > intent.amount
        ) {
            revert InvalidIntent();
        }
    }

    function bridgeWithLimits(BridgeIntent calldata intent) external payable nonReentrant returns (bytes32 requestId) {
        if (block.chainid != _route.sourceChainId || address(this) != _route.sourceBridge || msg.value != 0) {
            revert WrongDomain();
        }
        _assertIntent(intent);
        if (block.timestamp > intent.submissionDeadline) revert DeadlineExpired();
        if (intent.nonce != nonces[msg.sender]) revert NonceMismatch();
        _assertLocalAsset(_route);
        uint256 fee = calculateMoonPieFee(intent.amount);
        if (fee > intent.maxMoonPieFee) revert FeeLimitExceeded();
        uint256 net = intent.amount - fee;
        if (net < intent.minSourceNet) revert SourceNetTooLow();
        if (net < intent.minDestinationReceive) revert InvalidIntent();
        IBridgeAssistV3 assist = IBridgeAssistV3(_route.sourceAssist);
        if (net > assist.limitPerSend()) revert UnsupportedAssist();
        uint256 index = assist.getUserTransactionsAmount(address(this));
        bytes32 intentHash = hashIntent(intent);
        requestId = keccak256(abi.encode(block.chainid, address(this), msg.sender, intent.nonce, intentHash));
        nonces[msg.sender] = intent.nonce + 1;
        IERC20 token = IERC20(_route.sourceToken);
        uint256 beforeBalance = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), intent.amount);
        if (token.balanceOf(address(this)) - beforeBalance != intent.amount) revert UnexpectedTokenCredit();
        if (fee != 0) token.safeTransfer(TREASURY_ADDRESS, fee);
        token.forceApprove(address(assist), net);
        assist.send(net, Strings.toHexString(intent.recipient), _chainName(_route.destinationChainId));
        token.forceApprove(address(assist), 0);
        if (token.balanceOf(address(this)) != beforeBalance) revert UnexpectedTokenCredit();
        if (assist.getUserTransactionsAmount(address(this)) != index + 1) revert InvalidProtocolTransaction();
        (
            uint256 sentAmount,,
            address fromUser,
            string memory toUser,
            string memory fromChain,
            string memory toChain,
            uint256 protocolNonce,
        ) = assist.transactions(address(this), index);
        if (
            sentAmount != net || fromUser != address(this) || !_same(toUser, Strings.toHexString(intent.recipient))
                || !_same(fromChain, _chainName(_route.sourceChainId))
                || !_same(toChain, _chainName(_route.destinationChainId))
        ) {
            revert InvalidProtocolTransaction();
        }
        _sourceRequests[requestId] =
            SourceRecord(true, msg.sender, intent, intentHash, routeHash, fee, net, index, protocolNonce);
        emit BridgeInitiatedV3(
            requestId,
            routeHash,
            msg.sender,
            intent.recipient,
            intent.amount,
            fee,
            net,
            intent.routeVersion,
            intent.nonce,
            index,
            protocolNonce,
            intentHash
        );
    }

    /// @notice Only the configured relayer may attest to the canonical finalized source commitment.
    /// @dev Source block/hash/log references are attestations, not cryptographic proofs. No destination deadline.
    function completeBridgeWithCommitment(
        SourceCommitment calldata source,
        IBridgeAssistV3.FulfillTx calldata fulfillment,
        bytes[] calldata signatures
    ) external nonReentrant returns (uint256 actualReceived) {
        if (msg.sender != RELAYER_ADDRESS) revert OnlyRelayerAllowed();
        if (block.chainid != _route.destinationChainId || address(this) != _route.destinationBridge) {
            revert WrongDomain();
        }
        _assertLocalAsset(_route);
        _assertIntent(source.intent);
        if (
            source.sourceChainId != _route.sourceChainId || source.sourceBridge != _route.sourceBridge
                || source.sender == address(0) || source.intentHash != hashIntent(source.intent)
                || source.routeHash != routeHash
                || source.requestId
                    != keccak256(
                        abi.encode(
                            source.sourceChainId,
                            source.sourceBridge,
                            source.sender,
                            source.intent.nonce,
                            source.intentHash
                        )
                    ) || source.sourceFee != calculateMoonPieFee(source.intent.amount)
                || source.sourceFee > source.intent.maxMoonPieFee || source.sourceFee > source.intent.amount
                || source.sourceNet != source.intent.amount - source.sourceFee
                || source.sourceNet < source.intent.minSourceNet
                || source.sourceNet < source.intent.minDestinationReceive || source.sourceBlockNumber == 0
                || source.sourceBlockHash == bytes32(0) || source.sourceTxHash == bytes32(0)
        ) {
            revert InvalidCommitment();
        }
        if (
            fulfillment.amount != source.sourceNet || fulfillment.toUser != source.intent.recipient
                || !_same(fulfillment.fromUser, Strings.toHexString(source.sourceBridge))
                || !_same(fulfillment.fromChain, _chainName(source.sourceChainId))
                || fulfillment.nonce != source.assistNonce
        ) {
            revert InvalidProtocolTransaction();
        }
        bytes32 requestKey = keccak256(abi.encode(source.sourceChainId, source.sourceBridge, source.requestId));
        bytes32 protocolKey = keccak256(
            abi.encode(
                source.sourceChainId,
                source.sourceBridge,
                _route.sourceAssist,
                _route.destinationChainId,
                _route.destinationAssist,
                source.assistNonce
            )
        );
        if (completedSourceRequests[requestKey] || completedProtocolTransfers[protocolKey]) revert AlreadyCompleted();
        completedSourceRequests[requestKey] = true;
        completedProtocolTransfers[protocolKey] = true;
        IERC20 token = IERC20(_route.destinationToken);
        uint256 beforeBalance = token.balanceOf(source.intent.recipient);
        IBridgeAssistV3(_route.destinationAssist).fulfill(fulfillment, signatures);
        uint256 afterBalance = token.balanceOf(source.intent.recipient);
        if (afterBalance < beforeBalance) revert InsufficientDestinationCredit();
        actualReceived = afterBalance - beforeBalance;
        if (actualReceived != fulfillment.amount || actualReceived < source.intent.minDestinationReceive) {
            revert InsufficientDestinationCredit();
        }
        emit BridgeCompletedV3(
            source.requestId,
            routeHash,
            source.intent.recipient,
            _route.destinationToken,
            fulfillment.amount,
            actualReceived,
            requestKey,
            protocolKey
        );
    }

    function _chainName(uint256 chainId) private pure returns (string memory) {
        return string.concat("evm.", Strings.toString(chainId));
    }

    function _same(string memory a, string memory b) private pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }
}
