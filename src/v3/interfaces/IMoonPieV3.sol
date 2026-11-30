// SPDX-License-Identifier: MIT
pragma solidity ^0.8.22;

import {IBridgeAssistV3} from "./IBridgeAssistV3.sol";

interface IMoonPieV3 {
    struct BridgeIntent {
        bytes32 routeId;
        uint32 routeVersion;
        uint256 amount;
        address recipient;
        uint256 maxMoonPieFee;
        uint256 minSourceNet;
        uint256 minDestinationReceive;
        uint256 submissionDeadline;
        uint256 nonce;
    }

    struct RouteConfig {
        bytes32 routeId;
        uint32 routeVersion;
        uint256 sourceChainId;
        address sourceBridge;
        address sourceToken;
        address sourceAssist;
        uint256 destinationChainId;
        address destinationBridge;
        address destinationToken;
        address destinationAssist;
        uint8 tokenDecimals;
        uint256 moonPieFeeBps;
        uint256 assistFeeSend;
        uint256 assistFeeFulfill;
    }

    struct SourceCommitment {
        uint256 sourceChainId;
        address sourceBridge;
        bytes32 requestId;
        bytes32 intentHash;
        bytes32 routeHash;
        address sender;
        BridgeIntent intent;
        uint256 sourceFee;
        uint256 sourceNet;
        uint256 assistIndex;
        uint256 assistNonce;
        uint256 sourceBlockNumber;
        bytes32 sourceBlockHash;
        bytes32 sourceTxHash;
        uint256 sourceLogIndex;
    }

    struct SourceRecord {
        bool exists;
        address sender;
        BridgeIntent intent;
        bytes32 intentHash;
        bytes32 routeHash;
        uint256 sourceFee;
        uint256 sourceNet;
        uint256 assistIndex;
        uint256 assistNonce;
    }

    event BridgeInitiatedV3(
        bytes32 indexed requestId,
        bytes32 indexed routeHash,
        address indexed sender,
        address recipient,
        uint256 amount,
        uint256 sourceFee,
        uint256 sourceNet,
        uint32 routeVersion,
        uint256 senderNonce,
        uint256 assistIndex,
        uint256 assistNonce,
        bytes32 intentHash
    );
    event BridgeCompletedV3(
        bytes32 indexed requestId,
        bytes32 indexed routeHash,
        address indexed recipient,
        address token,
        uint256 amount,
        uint256 actualReceived,
        bytes32 sourceRequestReplayKey,
        bytes32 protocolReplayKey
    );

    function getRoute() external view returns (RouteConfig memory);
    function getSourceRequest(bytes32 requestId) external view returns (SourceRecord memory);
    function hashIntent(BridgeIntent calldata intent) external pure returns (bytes32);
    function bridgeWithLimits(BridgeIntent calldata intent) external payable returns (bytes32 requestId);
    function completeBridgeWithCommitment(
        SourceCommitment calldata source,
        IBridgeAssistV3.FulfillTx calldata fulfillment,
        bytes[] calldata signatures
    ) external returns (uint256 actualReceived);
}
