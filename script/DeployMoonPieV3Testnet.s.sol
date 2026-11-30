// SPDX-License-Identifier: MIT
pragma solidity ^0.8.22;

import {Script} from "forge-std/Script.sol";
import {TransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {MoonPieV3} from "../src/v3/MoonPieV3.sol";
import {IMoonPieV3} from "../src/v3/interfaces/IMoonPieV3.sol";

/// @notice Deployment-script SOURCE for later review. Not executed in BP-03.
/// @dev Requires separate activation approval and a reviewed two-chain address manifest.
///      Deploy fresh proxies; never upgrade or change authorities on legacy deployments.
contract DeployMoonPieV3Testnet is Script {
    error InvalidDeploymentManifest();
    event ProtectedTestnetDeployment(
        address implementation, address proxy, address bridgeOwner, address proxyAdminOwner
    );

    function run() external returns (address implementation, address proxy) {
        if (block.chainid != 84532 && block.chainid != 42421) revert InvalidDeploymentManifest();
        uint256 deployerKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address bridgeOwner = vm.envAddress("BRIDGE_OWNER");
        address proxyAdminOwner = vm.envAddress("PROXY_ADMIN_OWNER");
        address relayer = vm.envAddress("BRIDGE_RELAYER");
        address treasury = vm.envAddress("BRIDGE_TREASURY");
        if (
            bridgeOwner == address(0) || proxyAdminOwner == address(0) || relayer == address(0)
                || treasury == address(0) || bridgeOwner == relayer || proxyAdminOwner == relayer
        ) revert InvalidDeploymentManifest();
        uint256 version = vm.envUint("BRIDGE_ROUTE_VERSION");
        if (version == 0 || version > type(uint32).max) revert InvalidDeploymentManifest();
        IMoonPieV3.RouteConfig memory route = IMoonPieV3.RouteConfig({
            routeId: vm.envBytes32("BRIDGE_ROUTE_ID"),
            routeVersion: uint32(version),
            sourceChainId: 84532,
            sourceBridge: block.chainid == 84532 ? address(0) : vm.envAddress("SOURCE_BRIDGE"),
            sourceToken: address(bytes20(hex"036cbd53842c5426634e7929541ec2318f3dcf7e")),
            sourceAssist: address(bytes20(hex"10ad974526d621667dbae33e6fc92bf711f98054")),
            destinationChainId: 42421,
            destinationBridge: block.chainid == 42421 ? address(0) : vm.envAddress("DESTINATION_BRIDGE"),
            destinationToken: address(bytes20(hex"c33741fddebea854d265db6f9707900efb0211a2")),
            destinationAssist: address(bytes20(hex"ff91925108094cc5165a41e5b56e3f474a8071ea")),
            tokenDecimals: 6,
            moonPieFeeBps: 100,
            assistFeeSend: 0,
            assistFeeFulfill: 0
        });
        // Counterpart must be independently predicted/reviewed before either network deployment.
        if (
            (block.chainid == 84532 && route.destinationBridge == address(0))
                || (block.chainid == 42421 && route.sourceBridge == address(0))
        ) revert InvalidDeploymentManifest();

        vm.startBroadcast(deployerKey);
        MoonPieV3 logic = new MoonPieV3();
        // OZ5 creates its own ProxyAdmin, owned DIRECTLY by this approved governance address.
        TransparentUpgradeableProxy fresh = new TransparentUpgradeableProxy(
            address(logic),
            proxyAdminOwner,
            abi.encodeCall(MoonPieV3.initialize, (bridgeOwner, relayer, treasury, route))
        );
        vm.stopBroadcast();
        implementation = address(logic);
        proxy = address(fresh);
        emit ProtectedTestnetDeployment(implementation, proxy, bridgeOwner, proxyAdminOwner);
    }
}
