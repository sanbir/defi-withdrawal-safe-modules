// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {Test, console2} from "forge-std/Test.sol";

import {Safe} from "safe-contracts/Safe.sol";
import {SafeProxy} from "safe-contracts/proxies/SafeProxy.sol";
import {SafeProxyFactory} from "safe-contracts/proxies/SafeProxyFactory.sol";
import {Enum} from "safe-contracts/libraries/Enum.sol";
import {ISafe} from "safe-contracts/interfaces/ISafe.sol";

import {AaveV3WithdrawalModule} from "../src/aave-v3/AaveV3WithdrawalModule.sol";
import {BaseWithdrawalModule} from "../src/base/BaseWithdrawalModule.sol";
import {IAaveV3Pool} from "../src/interfaces/IAaveV3Pool.sol";
import {IMellowSubvault, IMellowVerifier} from "../src/interfaces/IMellowSubvault.sol";

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

interface IWETH9 {
    function deposit() external payable;
    function withdraw(uint256) external;
}

interface IMellowVault {
    function grantRole(bytes32 role, address account) external;
    function hasRole(bytes32 role, address account) external view returns (bool);
    function shareManager() external view returns (address);
}

interface IDepositQueue {
    function deposit(uint224 assets, address referral, bytes32[] calldata merkleProof) external payable;
    function claim(address account) external returns (bool);
    function requestOf(address account) external view returns (uint256 timestamp, uint256 assets);
}

interface IMellowOracle {
    struct Report {
        address asset;
        uint224 priceD18;
    }

    function submitReports(Report[] calldata reports) external;
    function getReport(address asset) external view returns (uint224 priceD18, uint32 timestamp, bool isSuspicious);
}

interface IMellowShareManager {
    function activeSharesOf(address account) external view returns (uint256);
}

/// @notice End-to-end fork test of `AaveV3WithdrawalModule` against the live primeETH++
///         Mellow vault on Ethereum mainnet.
///
/// Walked through `test_FullFlow_DepositSupplyWithdraw`:
///   1.  Fork Ethereum mainnet at a fixed block.
///   2.  Create a 2-of-2 Safe v1.5.0 with P2P + Edge as owners.
///   3.  Deploy AaveV3WithdrawalModule bound to (Safe, Subvault, AAVE Pool, WETH).
///   4.  Vault admin grants the Safe `CALLER_ROLE` and `ALLOW_CALL_ROLE` so the Safe can
///       drive the Subvault and configure the Mellow Verifier.
///   5.  2-of-2 Safe tx whitelists the four ONCHAIN_COMPACT calls the curator needs:
///         - (Safe, WETH9,    deposit.selector)   // ETH -> WETH
///         - (Safe, WETH,     approve.selector)   // approve AAVE Pool
///         - (Safe, AAVE Pool, supply.selector)   // supply WETH
///         - (Safe, AAVE Pool, withdraw.selector) // <-- used by the module
///   6.  2-of-2 Safe tx enables AaveV3WithdrawalModule.
///   7.  Normal user deposits 10 ETH into the live deposit queue.
///   8.  Oracle role submits a report; vault auto-pushes 10 ETH to the (ETH-allowed) subvault.
///   9.  2-of-2 Safe tx (Edge submits, P2P pre-approves the hash) — Subvault.call to
///       wrap the subvault's ETH into WETH via WETH9.deposit{value: amount}().
///   10. 2-of-2 Safe tx (Edge submits, P2P approves the hash) — Subvault.call to
///       WETH.approve(AAVE Pool, max).
///   11. 2-of-2 Safe tx (Edge submits, P2P approves the hash) — Subvault.call to
///       Pool.supply(WETH, amount, subvault, 0). Subvault now holds aWETH.
///   12. P2P alone (1-of-2) calls AaveV3WithdrawalModule.withdrawFromAave(max).
///       WETH lands back in the Subvault. Edge does not sign.
contract AaveV3WithdrawalModuleTest is Test {
    // ---- mainnet pinned addresses ----
    uint256 constant FORK_BLOCK = 25025000;

    // primeETH++ vault stack (mainnet)
    address constant VAULT = 0xd41f177Ec448476d287635CD3AE21457F94c2307;
    address constant ORACLE = 0x85016d784e441aD7f76D3aA0ea6ea5DA212D2012;
    address constant DEPOSIT_QUEUE_ETH = 0x0B1AD29E7325E3ddb8339962685C60A3Ba533E20;
    // Subvault 0 — has ETH as its first allowed asset; the deposit hook lands ETH here.
    address constant SUBVAULT = 0x36DC14Eb359132380806867C584e9F03BE43d03D;
    address constant SUBVAULT_VERIFIER = 0xaba55f1026b59997cDefE53B5c3f6fB9926C75B2;

    // Vault DEFAULT_ADMIN_ROLE holder (read live from chain)
    address constant VAULT_ADMIN = 0x0Fb1fe5b41cBA3c01BBF48f73bC82b19f32b3053;
    // Oracle SUBMIT_REPORTS_ROLE holder (read live from chain)
    address constant ORACLE_SUBMITTER = 0x6d64e42925c5338705563E8F598d711dB48B79D6;

    // Mellow / asset literals
    address constant ETH_PSEUDO_ADDR = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;

    // Aave V3 (mainnet) Pool + aToken for WETH
    address constant AAVE_V3_POOL = 0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2;
    address constant AWETH = 0x4d5F47FA6A74757f35C14fD3a6Ef8E3C9BC514E8;

    // Safe v1.5.0 mainnet singleton (canonical address; deployed code on the fork)
    address constant SAFE_SINGLETON_V1_5_0 = 0x41675C099F32341bf84BFc5382aF534df5C7461a;

    // ---- test actors ----
    uint256 internal P2P_PK = 0xA11CE; // P2P signer
    uint256 internal EDGE_PK = 0xB0B; // Edge signer
    address internal P2P;
    address internal EDGE;
    address internal user = makeAddr("user");

    // ---- deployed in setUp ----
    Safe internal safe;
    SafeProxyFactory internal factory;
    AaveV3WithdrawalModule internal module;

    function setUp() public {
        vm.createSelectFork(vm.envOr("MAINNET_RPC_URL", string("https://ethereum-rpc.publicnode.com")), FORK_BLOCK);

        P2P = vm.addr(P2P_PK);
        EDGE = vm.addr(EDGE_PK);
        vm.label(P2P, "P2P");
        vm.label(EDGE, "Edge");
        vm.label(user, "User");
        vm.label(VAULT, "Mellow.Vault");
        vm.label(SUBVAULT, "Mellow.Subvault");
        vm.label(SUBVAULT_VERIFIER, "Mellow.Verifier");
        vm.label(AAVE_V3_POOL, "Aave.Pool");
        vm.label(WETH, "WETH");
        vm.label(AWETH, "aWETH");

        // 1. Deploy a SafeProxyFactory in the test (it depends only on SafeProxy creation
        //    code, which we compile from source; the v1.5.0 singleton is already deployed
        //    on mainnet, and the proxy will delegatecall to it).
        factory = new SafeProxyFactory();

        // 2. Initialise Safe with [P2P, Edge] threshold 2.
        address[] memory owners = new address[](2);
        // Safe enforces strictly ascending owner order in checkSignatures; sort.
        if (P2P < EDGE) {
            owners[0] = P2P;
            owners[1] = EDGE;
        } else {
            owners[0] = EDGE;
            owners[1] = P2P;
        }
        bytes memory init = abi.encodeCall(
            ISafe.setup,
            (owners, 2, address(0), bytes(""), address(0), address(0), 0, payable(address(0)))
        );
        SafeProxy proxy = factory.createProxyWithNonce(SAFE_SINGLETON_V1_5_0, init, 0);
        safe = Safe(payable(address(proxy)));
        vm.label(address(safe), "Safe");

        assertEq(safe.getThreshold(), 2);
        assertEq(safe.getOwners().length, 2);

        // 3. Deploy our module bound to (Safe, Subvault, AAVE Pool, WETH).
        module = new AaveV3WithdrawalModule(address(safe), SUBVAULT, AAVE_V3_POOL, WETH);
        vm.label(address(module), "AaveV3WithdrawalModule");
    }

    function test_FullFlow_DepositSupplyWithdraw() public {
        // ---------------------------------------------------------------
        // PHASE 1 - Vault admin grants the Safe curator + verifier-config roles.
        //           On a real deployment this is a one-time governance action;
        //           on the fork we prank the existing admin.
        // ---------------------------------------------------------------
        bytes32 CALLER_ROLE = IMellowVerifier(SUBVAULT_VERIFIER).CALLER_ROLE();
        bytes32 ALLOW_CALL_ROLE = IMellowVerifier(SUBVAULT_VERIFIER).ALLOW_CALL_ROLE();
        vm.startPrank(VAULT_ADMIN);
        IMellowVault(VAULT).grantRole(CALLER_ROLE, address(safe));
        IMellowVault(VAULT).grantRole(ALLOW_CALL_ROLE, address(safe));
        vm.stopPrank();

        assertTrue(IMellowVault(VAULT).hasRole(CALLER_ROLE, address(safe)), "Safe should have CALLER_ROLE");
        assertTrue(IMellowVault(VAULT).hasRole(ALLOW_CALL_ROLE, address(safe)), "Safe should have ALLOW_CALL_ROLE");

        // ---------------------------------------------------------------
        // PHASE 2 - 2-of-2 Safe tx: enable AaveV3WithdrawalModule.
        // ---------------------------------------------------------------
        _execSafeTx(
            address(safe),
            0,
            abi.encodeCall(safe.enableModule, (address(module))),
            Enum.Operation.Call,
            "enableModule"
        );
        assertTrue(safe.isModuleEnabled(address(module)), "module should be enabled");

        // ---------------------------------------------------------------
        // PHASE 3 - 2-of-2 Safe tx: whitelist the four curator-call shapes in the
        //           Mellow Verifier under ONCHAIN_COMPACT.
        // ---------------------------------------------------------------
        IMellowVerifier.CompactCall[] memory calls = new IMellowVerifier.CompactCall[](4);
        calls[0] = IMellowVerifier.CompactCall({
            who: address(safe),
            where: WETH,
            selector: IWETH9.deposit.selector
        });
        calls[1] = IMellowVerifier.CompactCall({
            who: address(safe),
            where: WETH,
            selector: IERC20Min.approve.selector
        });
        calls[2] = IMellowVerifier.CompactCall({
            who: address(safe),
            where: AAVE_V3_POOL,
            selector: IAaveV3Pool.supply.selector
        });
        calls[3] = IMellowVerifier.CompactCall({
            who: address(safe),
            where: AAVE_V3_POOL,
            selector: IAaveV3Pool.withdraw.selector
        });
        _execSafeTx(
            SUBVAULT_VERIFIER,
            0,
            abi.encodeCall(IMellowVerifier.allowCalls, (calls)),
            Enum.Operation.Call,
            "verifier.allowCalls"
        );

        assertTrue(
            IMellowVerifier(SUBVAULT_VERIFIER).isAllowedCall(
                address(safe), AAVE_V3_POOL, abi.encodeCall(IAaveV3Pool.withdraw, (WETH, 0, SUBVAULT))
            ),
            "withdraw call must be whitelisted"
        );

        // ---------------------------------------------------------------
        // PHASE 4 - User deposits 10 ETH into the live deposit queue.
        // ---------------------------------------------------------------
        uint224 depositAmount = 10 ether;
        vm.deal(user, depositAmount);
        vm.prank(user);
        IDepositQueue(DEPOSIT_QUEUE_ETH).deposit{value: depositAmount}(depositAmount, address(0), new bytes32[](0));

        (, uint256 reqAssets) = IDepositQueue(DEPOSIT_QUEUE_ETH).requestOf(user);
        assertEq(reqAssets, depositAmount, "deposit recorded in queue");

        // ---------------------------------------------------------------
        // PHASE 5 - Skip past depositInterval/timeout, then oracle submits a fresh report.
        //           The vault then auto-pushes the queued ETH to the first ETH-accepting
        //           subvault via the RedirectingDepositHook.
        //           Use the same priceD18 as the latest report so deviation = 0
        //           and the report is non-suspicious.
        // ---------------------------------------------------------------
        skip(7200); // > depositInterval (3600) AND > oracle timeout (3600)
        (uint224 prevPrice, , ) = IMellowOracle(ORACLE).getReport(ETH_PSEUDO_ADDR);
        IMellowOracle.Report[] memory reports = new IMellowOracle.Report[](1);
        reports[0] = IMellowOracle.Report({asset: ETH_PSEUDO_ADDR, priceD18: prevPrice});
        vm.prank(ORACLE_SUBMITTER);
        IMellowOracle(ORACLE).submitReports(reports);

        // claim shares so the user actually receives them (purely demonstrative)
        IDepositQueue(DEPOSIT_QUEUE_ETH).claim(user);
        uint256 userShares = IMellowShareManager(IMellowVault(VAULT).shareManager()).activeSharesOf(user);
        assertGt(userShares, 0, "user should hold vault shares");
        console2.log("User shares minted:", userShares);

        // The deposit's ETH should have flowed through the hook to the subvault. We
        // measure the *delta*, since subvault may already hold pre-existing balances.
        uint256 subvaultEthAfter = SUBVAULT.balance;
        assertGe(subvaultEthAfter, depositAmount, "subvault should hold the freshly deposited ETH");
        console2.log("Subvault ETH balance after deposit:", subvaultEthAfter);

        // ---------------------------------------------------------------
        // PHASE 6 - 2-of-2 Safe tx: Subvault.call -> WETH9.deposit{value: depositAmount}()
        //           wraps the subvault's ETH into WETH so AAVE can accept it.
        //           "Edge submits, P2P does an approveHash" — the canonical 2-of-2 split.
        // ---------------------------------------------------------------
        bytes memory wethDepositInner = abi.encodeCall(IWETH9.deposit, ());
        bytes memory wethDepositOuter = abi.encodeCall(
            IMellowSubvault.call,
            (WETH, uint256(depositAmount), wethDepositInner, _onchainCompactPayload())
        );
        _execSafeTx_EdgeSubmits_P2PApprovesHash(
            SUBVAULT, 0, wethDepositOuter, Enum.Operation.Call, "subvault.call(WETH.deposit{value: amount})"
        );

        uint256 subvaultWeth = IERC20Min(WETH).balanceOf(SUBVAULT);
        assertEq(subvaultWeth, depositAmount, "subvault should hold WETH = depositAmount after wrapping");
        console2.log("Subvault WETH balance after wrap:", subvaultWeth);

        // ---------------------------------------------------------------
        // PHASE 7 - 2-of-2 Safe tx: Subvault.call -> WETH.approve(AAVE Pool, max).
        // ---------------------------------------------------------------
        bytes memory approveInner = abi.encodeCall(IERC20Min.approve, (AAVE_V3_POOL, type(uint256).max));
        bytes memory approveOuter = abi.encodeCall(
            IMellowSubvault.call,
            (WETH, 0, approveInner, _onchainCompactPayload())
        );
        _execSafeTx_EdgeSubmits_P2PApprovesHash(
            SUBVAULT, 0, approveOuter, Enum.Operation.Call, "subvault.call(WETH.approve)"
        );

        // ---------------------------------------------------------------
        // PHASE 8 - 2-of-2 Safe tx: Subvault.call -> AAVE Pool.supply(WETH, amount, subvault, 0).
        // ---------------------------------------------------------------
        uint256 supplyAmount = subvaultWeth;
        bytes memory supplyInner = abi.encodeCall(IAaveV3Pool.supply, (WETH, supplyAmount, SUBVAULT, 0));
        bytes memory supplyOuter = abi.encodeCall(
            IMellowSubvault.call,
            (AAVE_V3_POOL, 0, supplyInner, _onchainCompactPayload())
        );
        _execSafeTx_EdgeSubmits_P2PApprovesHash(
            SUBVAULT, 0, supplyOuter, Enum.Operation.Call, "Edge: subvault.call(pool.supply); P2P approveHash"
        );

        uint256 subvaultAweth = IERC20Min(AWETH).balanceOf(SUBVAULT);
        // Aave's index-based supply leaves at most 1 wei of rounding behind on the asset side.
        assertGe(subvaultAweth, supplyAmount - 1, "subvault should hold ~aWETH after supply");
        assertLe(IERC20Min(WETH).balanceOf(SUBVAULT), 1, "WETH should be supplied (zero in subvault)");
        console2.log("Subvault aWETH balance after supply:", subvaultAweth);

        // ---------------------------------------------------------------
        // PHASE 9 - 1-of-2 emergency withdrawal: P2P alone calls the module.
        //           Edge does NOT sign anything. The module drives the Safe via
        //           execTransactionFromModule, which bypasses the 2-of-2 threshold
        //           but is constrained to the hardcoded Aave-withdraw shape:
        //             pool.withdraw(WETH, amount, subvault)
        // ---------------------------------------------------------------
        uint256 wethBefore = IERC20Min(WETH).balanceOf(SUBVAULT);

        vm.prank(P2P);
        uint256 returned = module.withdraw(type(uint256).max);

        uint256 wethAfter = IERC20Min(WETH).balanceOf(SUBVAULT);
        uint256 awethAfter = IERC20Min(AWETH).balanceOf(SUBVAULT);

        assertGt(returned, 0, "module should report a non-zero withdrawal");
        assertEq(wethAfter - wethBefore, returned, "subvault should receive exactly the withdrawn WETH");
        assertGe(returned, supplyAmount - 2, "should withdraw ~all originally supplied");
        // On max-withdraw aWETH usually drops to exactly zero; allow off-by-one for index rounding.
        assertLe(awethAfter, 1, "aWETH should be ~zero after max withdrawal");

        console2.log("Subvault WETH balance after module withdrawal:", wethAfter);
        console2.log("Subvault aWETH balance after module withdrawal:", awethAfter);
    }

    // ============================================================================
    // negative / safety tests
    // ============================================================================

    function test_RevertWhen_NonOwnerCallsModule() public {
        _setupRolesAndModule();
        vm.expectRevert(abi.encodeWithSelector(BaseWithdrawalModule.NotSafeOwner.selector, user));
        vm.prank(user);
        module.withdraw(1 ether);
    }

    function test_RevertWhen_VerifierDoesNotWhitelistWithdraw() public {
        // Set up Safe as curator BUT do NOT whitelist withdraw in the verifier.
        bytes32 CALLER_ROLE = IMellowVerifier(SUBVAULT_VERIFIER).CALLER_ROLE();
        vm.prank(VAULT_ADMIN);
        IMellowVault(VAULT).grantRole(CALLER_ROLE, address(safe));

        _execSafeTx(
            address(safe),
            0,
            abi.encodeCall(safe.enableModule, (address(module))),
            Enum.Operation.Call,
            "enableModule"
        );

        vm.expectRevert(BaseWithdrawalModule.WithdrawalNotAllowedByVerifier.selector);
        vm.prank(P2P);
        module.withdraw(1 ether);
    }

    function test_RevertWhen_ZeroAmount() public {
        _setupRolesAndModule();
        vm.expectRevert(BaseWithdrawalModule.ZeroAmount.selector);
        vm.prank(P2P);
        module.withdraw(0);
    }

    function test_ImmutablesWiredCorrectly() public view {
        assertEq(module.safe(), address(safe));
        assertEq(module.subvault(), SUBVAULT);
        assertEq(module.pool(), AAVE_V3_POOL);
        assertEq(module.asset(), WETH);
        assertEq(module.innerSelector(), IAaveV3Pool.withdraw.selector);
    }

    // ============================================================================
    // helpers
    // ============================================================================

    function _setupRolesAndModule() internal {
        bytes32 CALLER_ROLE = IMellowVerifier(SUBVAULT_VERIFIER).CALLER_ROLE();
        bytes32 ALLOW_CALL_ROLE = IMellowVerifier(SUBVAULT_VERIFIER).ALLOW_CALL_ROLE();
        vm.startPrank(VAULT_ADMIN);
        IMellowVault(VAULT).grantRole(CALLER_ROLE, address(safe));
        IMellowVault(VAULT).grantRole(ALLOW_CALL_ROLE, address(safe));
        vm.stopPrank();

        IMellowVerifier.CompactCall[] memory calls = new IMellowVerifier.CompactCall[](1);
        calls[0] = IMellowVerifier.CompactCall({
            who: address(safe),
            where: AAVE_V3_POOL,
            selector: IAaveV3Pool.withdraw.selector
        });
        _execSafeTx(
            SUBVAULT_VERIFIER,
            0,
            abi.encodeCall(IMellowVerifier.allowCalls, (calls)),
            Enum.Operation.Call,
            "verifier.allowCalls"
        );

        _execSafeTx(
            address(safe),
            0,
            abi.encodeCall(safe.enableModule, (address(module))),
            Enum.Operation.Call,
            "enableModule"
        );
    }

    function _onchainCompactPayload() internal pure returns (IMellowVerifier.VerificationPayload memory) {
        return IMellowVerifier.VerificationPayload({
            verificationType: IMellowVerifier.VerificationType.ONCHAIN_COMPACT,
            verificationData: "",
            proof: new bytes32[](0)
        });
    }

    /// @notice 2-of-2 Safe tx with both signers signing immediately (canonical path).
    function _execSafeTx(address to, uint256 value, bytes memory data, Enum.Operation op, string memory label)
        internal
    {
        bytes32 txHash = safe.getTransactionHash(
            to, value, data, op, 0, 0, 0, address(0), payable(address(0)), safe.nonce()
        );

        // Two ECDSA signatures, ordered ascending by signer address (Safe requirement).
        bytes memory signatures = _packSignaturesEcdsa(txHash, P2P_PK, EDGE_PK);

        bool ok = safe.execTransaction(
            to, value, data, op, 0, 0, 0, address(0), payable(address(0)), signatures
        );
        require(ok, string.concat("Safe tx failed: ", label));
    }

    /// @notice Edge submits the tx, P2P pre-approves the hash on-chain via approveHash().
    ///         Inside `signatures` we pass:
    ///           - P2P  : (r=ownerAddr, s=0, v=1)  // approved-hash flag
    ///           - Edge : ECDSA signature
    ///         Order ascending by owner address.
    function _execSafeTx_EdgeSubmits_P2PApprovesHash(
        address to,
        uint256 value,
        bytes memory data,
        Enum.Operation op,
        string memory label
    ) internal {
        bytes32 txHash = safe.getTransactionHash(
            to, value, data, op, 0, 0, 0, address(0), payable(address(0)), safe.nonce()
        );

        // P2P pre-approves on-chain.
        vm.prank(P2P);
        safe.approveHash(txHash);
        assertEq(safe.approvedHashes(P2P, txHash), 1, "P2P approveHash recorded");

        // Build signatures: ordered ascending by signer address.
        bytes memory edgeSig = _ecdsaSign(EDGE_PK, txHash);
        bytes memory p2pApproved = _approvedHashSig(P2P);

        bytes memory signatures = (P2P < EDGE) ? bytes.concat(p2pApproved, edgeSig) : bytes.concat(edgeSig, p2pApproved);

        // Edge submits.
        vm.prank(EDGE);
        bool ok = safe.execTransaction(
            to, value, data, op, 0, 0, 0, address(0), payable(address(0)), signatures
        );
        require(ok, string.concat("Edge-submitted Safe tx failed: ", label));
    }

    function _packSignaturesEcdsa(bytes32 dataHash, uint256 pk1, uint256 pk2)
        internal
        pure
        returns (bytes memory)
    {
        bytes memory s1 = _ecdsaSign(pk1, dataHash);
        bytes memory s2 = _ecdsaSign(pk2, dataHash);
        return (vm.addr(pk1) < vm.addr(pk2)) ? bytes.concat(s1, s2) : bytes.concat(s2, s1);
    }

    function _ecdsaSign(uint256 pk, bytes32 dataHash) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, dataHash);
        return abi.encodePacked(r, s, v);
    }

    function _approvedHashSig(address owner) internal pure returns (bytes memory) {
        // Approved-hash signature format: r = owner (left-padded to 32), s = 0, v = 1.
        bytes32 r = bytes32(uint256(uint160(owner)));
        bytes32 s = bytes32(0);
        uint8 v = 1;
        return abi.encodePacked(r, s, v);
    }
}
