// SPDX-License-Identifier: MIT
pragma solidity ^0.8.22;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {
    TransparentUpgradeableProxy,
    ITransparentUpgradeableProxy
} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {MoonPieV3} from "../../../src/v3/MoonPieV3.sol";
import {IMoonPieV3} from "../../../src/v3/interfaces/IMoonPieV3.sol";
import {IBridgeAssistV3} from "../../../src/v3/interfaces/IBridgeAssistV3.sol";

// Disposable in-memory fixtures only. No fork, remote signing or network transaction.
contract FixtureUSDC is ERC20 {
    constructor() ERC20("Fixture USDC", "USDC") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address account, uint256 amount) external {
        _mint(account, amount);
    }
}

contract FixtureAssist {
    struct Transaction {
        uint256 amount;
        uint256 timestamp;
        address fromUser;
        string toUser;
        string fromChain;
        string toChain;
        uint256 nonce;
        uint256 sourceBlock;
    }
    address public TOKEN;
    uint256 public feeSend;
    uint256 public feeFulfill;
    uint256 public limitPerSend;
    uint256 public nonce;
    uint256 public creditDiscount;
    bool public skipDebit;
    bool public wrongProtocol;
    bool public reenter;
    bytes public reentryPayload;
    mapping(address => Transaction[]) public transactions;

    function configure(address token) external {
        TOKEN = token;
        limitPerSend = 100_000_000;
        nonce = 100;
    }

    function setFees(uint256 sendFee, uint256 fulfillFee) external {
        feeSend = sendFee;
        feeFulfill = fulfillFee;
    }

    function setToken(address token) external {
        TOKEN = token;
    }

    function setCreditDiscount(uint256 value) external {
        creditDiscount = value;
    }

    function setWrongProtocol(bool value) external {
        wrongProtocol = value;
    }

    function setSkipDebit(bool value) external {
        skipDebit = value;
    }

    function setReenter(bool value) external {
        reenter = value;
    }

    function setReentryPayload(bytes calldata value) external {
        reentryPayload = value;
        reenter = true;
    }

    function getUserTransactionsAmount(address user) external view returns (uint256) {
        return transactions[user].length;
    }

    function send(uint256 amount, string calldata recipient, string calldata chain) external {
        require(amount >= 10_000 && amount <= limitPerSend, "protocol amount bound");
        if (reenter) _attemptReentry();
        if (!skipDebit) IERC20(TOKEN).transferFrom(msg.sender, address(this), amount);
        transactions[msg.sender].push(
            Transaction(
                amount,
                block.timestamp,
                msg.sender,
                recipient,
                wrongProtocol ? "evm.1" : string.concat("evm.", Strings.toString(block.chainid)),
                chain,
                nonce++,
                block.number
            )
        );
    }

    function fulfill(IBridgeAssistV3.FulfillTx calldata tx_, bytes[] calldata signatures) external {
        require(signatures.length == 1 && keccak256(signatures[0]) == keccak256(hex"1234"), "invalid signature");
        if (reenter) _attemptReentry();
        FixtureUSDC(TOKEN).mint(tx_.toUser, tx_.amount - creditDiscount);
    }

    function _attemptReentry() internal {
        (bool success, bytes memory reason) = msg.sender.call(reentryPayload);
        require(
            !success && reason.length >= 4 && bytes4(reason) == bytes4(keccak256("ReentrancyGuardReentrantCall()")),
            "expected guarded reentry rejection"
        );
    }
}

contract FixtureUpgrade is MoonPieV3 {
    function revision() external pure returns (uint256) {
        return 4;
    }
}

contract MoonPieV3Test is Test {
    MoonPieV3 implementation;
    MoonPieV3 sourceBridge;
    MoonPieV3 destinationBridge;
    FixtureUSDC sourceToken;
    FixtureUSDC destinationToken;
    FixtureAssist sourceAssist;
    FixtureAssist destinationAssist;
    IMoonPieV3.RouteConfig route;
    address bridgeOwner = address(0x1111);
    address adminOwner = address(0x2222);
    address relayer = address(0x3333);
    address treasury = address(0x4444);
    address user = address(0x5555);
    address recipient = address(0x6666);
    bytes32 constant ADMIN_SLOT = 0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103;

    function setUp() public {
        vm.chainId(84532);
        vm.warp(1_000_000);
        vm.roll(100);
        address st = address(bytes20(hex"036cbd53842c5426634e7929541ec2318f3dcf7e"));
        address dt = address(bytes20(hex"c33741fddebea854d265db6f9707900efb0211a2"));
        address sa = address(bytes20(hex"10ad974526d621667dbae33e6fc92bf711f98054"));
        address da = address(bytes20(hex"ff91925108094cc5165a41e5b56e3f474a8071ea"));
        vm.etch(st, address(new FixtureUSDC()).code);
        vm.etch(dt, address(new FixtureUSDC()).code);
        vm.etch(sa, address(new FixtureAssist()).code);
        vm.etch(da, address(new FixtureAssist()).code);
        sourceToken = FixtureUSDC(st);
        destinationToken = FixtureUSDC(dt);
        sourceAssist = FixtureAssist(sa);
        destinationAssist = FixtureAssist(da);
        sourceAssist.configure(st);
        destinationAssist.configure(dt);
        implementation = new MoonPieV3();
        // CREATE addresses depend only on sender/nonce; initializer payload can safely include the counterpart.
        address predictedSource = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        address predictedDestination = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
        route = IMoonPieV3.RouteConfig(
            keccak256("base-sepolia-usdc-to-asset-testnet-usdc"),
            3,
            84532,
            predictedSource,
            st,
            sa,
            42421,
            predictedDestination,
            dt,
            da,
            6,
            100,
            0,
            0
        );
        sourceBridge = MoonPieV3(
            address(
                new TransparentUpgradeableProxy(
                    address(implementation),
                    adminOwner,
                    abi.encodeCall(MoonPieV3.initialize, (bridgeOwner, relayer, treasury, route))
                )
            )
        );
        vm.chainId(42421);
        destinationBridge = MoonPieV3(
            address(
                new TransparentUpgradeableProxy(
                    address(implementation),
                    adminOwner,
                    abi.encodeCall(MoonPieV3.initialize, (bridgeOwner, relayer, treasury, route))
                )
            )
        );
        assertEq(address(sourceBridge), predictedSource);
        assertEq(address(destinationBridge), predictedDestination);
        vm.chainId(84532);
        sourceToken.mint(user, 1_000_000_000);
        vm.prank(user);
        sourceToken.approve(address(sourceBridge), type(uint256).max);
    }

    function intent(uint256 nonce) internal view returns (IMoonPieV3.BridgeIntent memory) {
        return IMoonPieV3.BridgeIntent(
            route.routeId, 3, 1_000_000, recipient, 10_000, 990_000, 990_000, block.timestamp + 30, nonce
        );
    }

    function originate() internal returns (IMoonPieV3.SourceCommitment memory c) {
        vm.chainId(84532);
        IMoonPieV3.BridgeIntent memory i = intent(sourceBridge.nonces(user));
        vm.prank(user);
        bytes32 requestId = sourceBridge.bridgeWithLimits(i);
        IMoonPieV3.SourceRecord memory record = sourceBridge.getSourceRequest(requestId);
        c = IMoonPieV3.SourceCommitment(
            84532,
            address(sourceBridge),
            requestId,
            record.intentHash,
            record.routeHash,
            user,
            i,
            record.sourceFee,
            record.sourceNet,
            record.assistIndex,
            record.assistNonce,
            100,
            keccak256("fixture source block"),
            keccak256(abi.encode(requestId)),
            0
        );
    }

    function fulfill(IMoonPieV3.SourceCommitment memory c) internal pure returns (IBridgeAssistV3.FulfillTx memory) {
        return IBridgeAssistV3.FulfillTx(
            c.sourceNet, Strings.toHexString(c.sourceBridge), c.intent.recipient, "evm.84532", c.assistNonce
        );
    }

    function signatures() internal pure returns (bytes[] memory s) {
        s = new bytes[](1);
        s[0] = hex"1234";
    }

    function complete(IMoonPieV3.SourceCommitment memory c) internal returns (uint256) {
        vm.chainId(42421);
        vm.prank(relayer);
        return destinationBridge.completeBridgeWithCommitment(c, fulfill(c), signatures());
    }

    function testAtomicInitializationAndExplicitOwners() public view {
        assertEq(sourceBridge.owner(), bridgeOwner);
        assertEq(sourceBridge.RELAYER_ADDRESS(), relayer);
        assertEq(destinationBridge.owner(), bridgeOwner);
        address actualAdmin = address(uint160(uint256(vm.load(address(sourceBridge), ADMIN_SLOT))));
        assertEq(ProxyAdmin(actualAdmin).owner(), adminOwner);
        assertTrue(actualAdmin != adminOwner);
        assertTrue(actualAdmin != bridgeOwner);
    }

    function testImplementationAndProxyCannotReinitialize() public {
        vm.expectRevert();
        implementation.initialize(bridgeOwner, relayer, treasury, route);
        vm.expectRevert();
        sourceBridge.initialize(bridgeOwner, relayer, treasury, route);
    }

    function testCorrectFreshAdminCanUpgradeInLocalFixtureOnly() public {
        address actualAdmin = address(uint160(uint256(vm.load(address(sourceBridge), ADMIN_SLOT))));
        FixtureUpgrade next = new FixtureUpgrade();
        vm.prank(adminOwner);
        ProxyAdmin(actualAdmin).upgradeAndCall(ITransparentUpgradeableProxy(address(sourceBridge)), address(next), "");
        assertEq(FixtureUpgrade(address(sourceBridge)).revision(), 4);
        assertEq(sourceBridge.owner(), bridgeOwner);
        assertEq(sourceBridge.getRoute().routeId, route.routeId);
    }

    function testWrongActorCannotUpgradeFixture() public {
        address actualAdmin = address(uint160(uint256(vm.load(address(sourceBridge), ADMIN_SLOT))));
        vm.prank(bridgeOwner);
        vm.expectRevert();
        ProxyAdmin(actualAdmin)
            .upgradeAndCall(ITransparentUpgradeableProxy(address(sourceBridge)), address(implementation), "");
    }

    function testExactSourceDebitFeeNetNonceAndProtocolIndex() public {
        IMoonPieV3.SourceCommitment memory c = originate();
        assertEq(sourceToken.balanceOf(user), 999_000_000);
        assertEq(sourceToken.balanceOf(treasury), 10_000);
        assertEq(sourceToken.balanceOf(address(sourceAssist)), 990_000);
        assertEq(sourceToken.balanceOf(address(sourceBridge)), 0);
        assertEq(sourceToken.allowance(address(sourceBridge), address(sourceAssist)), 0);
        assertEq(c.assistIndex, 0);
        assertEq(c.assistNonce, 100);
        assertEq(sourceBridge.nonces(user), 1);
    }

    function testSameSecondRequestsRemainDistinct() public {
        IMoonPieV3.SourceCommitment memory a = originate();
        IMoonPieV3.SourceCommitment memory b = originate();
        assertTrue(a.requestId != b.requestId);
        assertTrue(a.intentHash != b.intentHash);
        assertEq(b.assistIndex, 1);
        assertEq(b.assistNonce, 101);
    }

    function testExpiredSourceDoesNotDebitOrConsumeNonce() public {
        IMoonPieV3.BridgeIntent memory i = intent(0);
        i.submissionDeadline = block.timestamp - 1;
        vm.prank(user);
        vm.expectRevert(MoonPieV3.DeadlineExpired.selector);
        sourceBridge.bridgeWithLimits(i);
        assertEq(sourceToken.balanceOf(user), 1_000_000_000);
        assertEq(sourceBridge.nonces(user), 0);
    }

    function testMaxFeeAndMinimumNetBeforeDebit() public {
        IMoonPieV3.BridgeIntent memory i = intent(0);
        i.maxMoonPieFee = 9_999;
        vm.prank(user);
        vm.expectRevert(MoonPieV3.FeeLimitExceeded.selector);
        sourceBridge.bridgeWithLimits(i);
        i.maxMoonPieFee = 10_000;
        i.minSourceNet = 990_001;
        vm.prank(user);
        vm.expectRevert(MoonPieV3.SourceNetTooLow.selector);
        sourceBridge.bridgeWithLimits(i);
        assertEq(sourceToken.balanceOf(user), 1_000_000_000);
        assertEq(sourceBridge.nonces(user), 0);
    }

    function testWrongRouteVersionZeroRecipientAndNonceFail() public {
        IMoonPieV3.BridgeIntent memory i = intent(1);
        vm.prank(user);
        vm.expectRevert(MoonPieV3.NonceMismatch.selector);
        sourceBridge.bridgeWithLimits(i);
        i.nonce = 0;
        i.routeVersion = 2;
        vm.prank(user);
        vm.expectRevert(MoonPieV3.InvalidIntent.selector);
        sourceBridge.bridgeWithLimits(i);
        i.routeVersion = 3;
        i.recipient = address(0);
        vm.prank(user);
        vm.expectRevert(MoonPieV3.InvalidIntent.selector);
        sourceBridge.bridgeWithLimits(i);
    }

    function testMainnetAndDestinationCannotOriginate() public {
        IMoonPieV3.BridgeIntent memory i = intent(0);
        vm.chainId(8453);
        vm.prank(user);
        vm.expectRevert(MoonPieV3.WrongDomain.selector);
        sourceBridge.bridgeWithLimits(i);
        vm.chainId(42421);
        vm.prank(user);
        vm.expectRevert(MoonPieV3.WrongDomain.selector);
        destinationBridge.bridgeWithLimits(i);
    }

    function testNativeValueRejectedForERC20() public {
        vm.deal(user, 1);
        IMoonPieV3.BridgeIntent memory i = intent(0);
        vm.prank(user);
        vm.expectRevert(MoonPieV3.WrongDomain.selector);
        sourceBridge.bridgeWithLimits{value: 1}(i);
    }

    function testAssistFeeAndTokenMappingDriftFailBeforeDebit() public {
        IMoonPieV3.BridgeIntent memory i = intent(0);
        sourceAssist.setFees(1, 0);
        vm.prank(user);
        vm.expectRevert(MoonPieV3.UnsupportedAssist.selector);
        sourceBridge.bridgeWithLimits(i);
        sourceAssist.setFees(0, 0);
        sourceAssist.setToken(address(destinationToken));
        vm.prank(user);
        vm.expectRevert(MoonPieV3.UnsupportedAssist.selector);
        sourceBridge.bridgeWithLimits(i);
        assertEq(sourceToken.balanceOf(user), 1_000_000_000);
    }

    function testSourceProtocolMismatchRollsBackDebitAndNonce() public {
        sourceAssist.setWrongProtocol(true);
        IMoonPieV3.BridgeIntent memory i = intent(0);
        vm.prank(user);
        vm.expectRevert(MoonPieV3.InvalidProtocolTransaction.selector);
        sourceBridge.bridgeWithLimits(i);
        assertEq(sourceToken.balanceOf(user), 1_000_000_000);
        assertEq(sourceBridge.nonces(user), 0);
    }

    function testAssistMustActuallyDebitSource() public {
        sourceAssist.setSkipDebit(true);
        IMoonPieV3.BridgeIntent memory i = intent(0);
        vm.prank(user);
        vm.expectRevert(MoonPieV3.UnexpectedTokenCredit.selector);
        sourceBridge.bridgeWithLimits(i);
    }

    function testDustAndOverLimitRollback() public {
        IMoonPieV3.BridgeIntent memory i = intent(0);
        i.amount = 1;
        i.maxMoonPieFee = 0;
        i.minSourceNet = 1;
        i.minDestinationReceive = 1;
        vm.prank(user);
        vm.expectRevert();
        sourceBridge.bridgeWithLimits(i);
        i.amount = 200_000_000;
        i.maxMoonPieFee = 2_000_000;
        i.minSourceNet = 198_000_000;
        i.minDestinationReceive = 198_000_000;
        vm.prank(user);
        vm.expectRevert(MoonPieV3.UnsupportedAssist.selector);
        sourceBridge.bridgeWithLimits(i);
        assertEq(sourceBridge.nonces(user), 0);
    }

    function testFuzzFeeCalculationHasNoUint256Overflow(uint256 amount) public view {
        uint256 expected = amount / 100 + (amount % 100) / 100;
        assertEq(sourceBridge.calculateMoonPieFee(amount), expected);
    }

    function testFuzzExactSourceAmounts(uint256 amount) public {
        amount = bound(amount, 20_000, 100_000_000);
        IMoonPieV3.BridgeIntent memory i = intent(0);
        i.amount = amount;
        i.maxMoonPieFee = amount / 100;
        i.minSourceNet = amount - i.maxMoonPieFee;
        i.minDestinationReceive = i.minSourceNet;
        vm.prank(user);
        bytes32 requestId = sourceBridge.bridgeWithLimits(i);
        IMoonPieV3.SourceRecord memory record = sourceBridge.getSourceRequest(requestId);
        assertEq(record.sourceFee, amount / 100);
        assertEq(record.sourceNet, amount - amount / 100);
        assertEq(sourceToken.balanceOf(user), 1_000_000_000 - amount);
    }

    function testZeroAmountAndImpossibleDestinationMinimumReject() public {
        IMoonPieV3.BridgeIntent memory i = intent(0);
        i.amount = 0;
        vm.prank(user);
        vm.expectRevert(MoonPieV3.InvalidIntent.selector);
        sourceBridge.bridgeWithLimits(i);
        i.amount = 1_000_000;
        i.minDestinationReceive = 1_000_001;
        vm.prank(user);
        vm.expectRevert(MoonPieV3.InvalidIntent.selector);
        sourceBridge.bridgeWithLimits(i);
    }

    function testSourceAndDestinationReentrancyAreGuarded() public {
        sourceAssist.setReentryPayload(abi.encodeCall(IMoonPieV3.bridgeWithLimits, (intent(0))));
        IMoonPieV3.SourceCommitment memory c = originate();
        destinationAssist.setReentryPayload(
            abi.encodeCall(IMoonPieV3.completeBridgeWithCommitment, (c, fulfill(c), signatures()))
        );
        assertEq(complete(c), 990_000);
    }

    function testWrongConfigurationAndGovernanceRolesReject() public {
        IMoonPieV3.RouteConfig memory bad = route;
        bad.sourceBridge = address(0);
        bad.tokenDecimals = 18;
        vm.expectRevert(MoonPieV3.InvalidConfiguration.selector);
        new TransparentUpgradeableProxy(
            address(implementation),
            adminOwner,
            abi.encodeCall(MoonPieV3.initialize, (bridgeOwner, relayer, treasury, bad))
        );
        bad = route;
        bad.sourceBridge = address(0);
        vm.expectRevert(MoonPieV3.InvalidConfiguration.selector);
        new TransparentUpgradeableProxy(
            address(implementation), adminOwner, abi.encodeCall(MoonPieV3.initialize, (relayer, relayer, treasury, bad))
        );
        vm.chainId(1);
        vm.expectRevert(MoonPieV3.WrongDomain.selector);
        new TransparentUpgradeableProxy(
            address(implementation),
            adminOwner,
            abi.encodeCall(MoonPieV3.initialize, (bridgeOwner, relayer, treasury, bad))
        );
    }

    function testDestinationRequiresAuthorizedCommitmentAttestor() public {
        IMoonPieV3.SourceCommitment memory c = originate();
        vm.chainId(42421);
        vm.prank(user);
        vm.expectRevert(MoonPieV3.OnlyRelayerAllowed.selector);
        destinationBridge.completeBridgeWithCommitment(c, fulfill(c), signatures());
    }

    function testDestinationCreditAndBothReplayGuards() public {
        IMoonPieV3.SourceCommitment memory c = originate();
        assertEq(complete(c), 990_000);
        assertEq(destinationToken.balanceOf(recipient), 990_000);
        vm.expectRevert(MoonPieV3.AlreadyCompleted.selector);
        complete(c);
    }

    function testDestinationCanCompleteAfterSourceDeadline() public {
        IMoonPieV3.SourceCommitment memory c = originate();
        vm.warp(c.intent.submissionDeadline + 100_000);
        assertEq(complete(c), 990_000);
    }

    function testMismatchedSourceDomainAndIntentCommitmentReject() public {
        IMoonPieV3.SourceCommitment memory c = originate();
        c.sourceBridge = address(0xdead);
        vm.expectRevert(MoonPieV3.InvalidCommitment.selector);
        complete(c);
        c.sourceBridge = address(sourceBridge);
        c.intent.minDestinationReceive = 1;
        vm.expectRevert(MoonPieV3.InvalidCommitment.selector);
        complete(c);
    }

    function testMissingCanonicalReferenceRejects() public {
        IMoonPieV3.SourceCommitment memory c = originate();
        c.sourceBlockHash = bytes32(0);
        vm.expectRevert(MoonPieV3.InvalidCommitment.selector);
        complete(c);
    }

    function testWrongRecipientAndProtocolNonceReject() public {
        IMoonPieV3.SourceCommitment memory c = originate();
        IBridgeAssistV3.FulfillTx memory f = fulfill(c);
        f.toUser = user;
        vm.chainId(42421);
        vm.prank(relayer);
        vm.expectRevert(MoonPieV3.InvalidProtocolTransaction.selector);
        destinationBridge.completeBridgeWithCommitment(c, f, signatures());
        f.toUser = recipient;
        f.nonce++;
        vm.prank(relayer);
        vm.expectRevert(MoonPieV3.InvalidProtocolTransaction.selector);
        destinationBridge.completeBridgeWithCommitment(c, f, signatures());
    }

    function testInvalidSignatureAndInsufficientCreditRestoreReplayGuards() public {
        IMoonPieV3.SourceCommitment memory c = originate();
        vm.chainId(42421);
        bytes[] memory bad = new bytes[](0);
        vm.prank(relayer);
        vm.expectRevert();
        destinationBridge.completeBridgeWithCommitment(c, fulfill(c), bad);
        destinationAssist.setCreditDiscount(1);
        vm.expectRevert(MoonPieV3.InsufficientDestinationCredit.selector);
        complete(c);
        assertEq(destinationToken.balanceOf(recipient), 0);
        destinationAssist.setCreditDiscount(0);
        assertEq(complete(c), 990_000);
    }

    function testProtocolReplayCannotUseDifferentSourceRequest() public {
        IMoonPieV3.SourceCommitment memory a = originate();
        IMoonPieV3.SourceCommitment memory b = originate();
        complete(a);
        b.assistNonce = a.assistNonce;
        vm.expectRevert(MoonPieV3.AlreadyCompleted.selector);
        complete(b);
    }

    function testDestinationAssistDriftRejects() public {
        IMoonPieV3.SourceCommitment memory c = originate();
        destinationAssist.setFees(0, 1);
        vm.expectRevert(MoonPieV3.UnsupportedAssist.selector);
        complete(c);
    }

    function testRouteHashesAndRequestVectorMatchABIEncoding() public {
        assertEq(sourceBridge.routeHash(), keccak256(abi.encode(route)));
        assertEq(sourceBridge.routeHash(), destinationBridge.routeHash());
        IMoonPieV3.SourceCommitment memory c = originate();
        assertEq(c.intentHash, keccak256(abi.encode(c.intent)));
        assertEq(
            c.requestId, keccak256(abi.encode(uint256(84532), address(sourceBridge), user, uint256(0), c.intentHash))
        );
    }

    function testStaticCrossLanguageHashVectors() public view {
        // Independently generated viem vectors in abi/hash-vectors.json; fixture identities only.
        IMoonPieV3.RouteConfig memory r = route;
        r.routeId = keccak256("moonpie.bridge.testnet.usdc.v3");
        r.sourceBridge = 0x1111111111111111111111111111111111111111;
        r.destinationBridge = 0x2222222222222222222222222222222222222222;
        IMoonPieV3.BridgeIntent memory i = IMoonPieV3.BridgeIntent(
            r.routeId,
            3,
            1_000_000,
            0x4444444444444444444444444444444444444444,
            10_000,
            990_000,
            990_000,
            1_700_000_000,
            7
        );
        bytes32 ih = sourceBridge.hashIntent(i);
        bytes32 rid = keccak256(
            abi.encode(uint256(84532), r.sourceBridge, 0x3333333333333333333333333333333333333333, uint256(7), ih)
        );
        assertEq(keccak256(abi.encode(r)), 0x4232ce18a4dd2cf7ef8f37929ade24fad4f9705dfe0b1b0c033cea26c928ec2c);
        assertEq(ih, 0x90039d6c4c373447d83743cacd3a629f898dcd1141eeca7d8c14c1b5311000b8);
        assertEq(rid, 0xe33ecd3ad9d5515715a8db078b78f45ef6b23bbff03257bdf71efb101ef6185d);
        assertEq(
            keccak256(abi.encode(uint256(84532), r.sourceBridge, rid)),
            0x8468058be288971dd2e6b468d5e23a0de1675d4d6d512fef627cdacde7d110ba
        );
        assertEq(
            keccak256(
                abi.encode(
                    uint256(84532), r.sourceBridge, r.sourceAssist, uint256(42421), r.destinationAssist, uint256(123)
                )
            ),
            0x093585be595f647ab31f46a31b6908f1ce14aa8ac6767ac930a06b31ed0389f3
        );
    }
}
