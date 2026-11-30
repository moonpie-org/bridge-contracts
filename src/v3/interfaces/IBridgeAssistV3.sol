// SPDX-License-Identifier: MIT
pragma solidity ^0.8.22;

/// @notice Versioned adapter for the existing USDC assist protocol. No new assist is deployed.
interface IBridgeAssistV3 {
    struct FulfillTx {
        uint256 amount;
        string fromUser;
        address toUser;
        string fromChain;
        uint256 nonce;
    }

    function TOKEN() external view returns (address);
    function feeSend() external view returns (uint256);
    function feeFulfill() external view returns (uint256);
    function limitPerSend() external view returns (uint256);
    function getUserTransactionsAmount(address user) external view returns (uint256);
    function transactions(address user, uint256 index)
        external
        view
        returns (
            uint256 amount,
            uint256 timestamp,
            address fromUser,
            string memory toUser,
            string memory fromChain,
            string memory toChain,
            uint256 nonce,
            uint256 sourceBlock
        );
    function send(uint256 amount, string calldata toUser, string calldata toChain) external payable;
    function fulfill(FulfillTx calldata transaction, bytes[] calldata signatures) external;
}
