// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {Test, console2} from "forge-std/Test.sol";

import {Safe} from "safe-contracts/Safe.sol";
import {SafeProxy} from "safe-contracts/proxies/SafeProxy.sol";
import {SafeProxyFactory} from "safe-contracts/proxies/SafeProxyFactory.sol";
import {Enum} from "safe-contracts/libraries/Enum.sol";
import {ISafe} from "safe-contracts/interfaces/ISafe.sol";

import {IMellowSubvault, IMellowVerifier} from "../src/interfaces/IMellowSubvault.sol";

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function decimals() external view returns (uint8);
    function symbol() external view returns (string memory);
}

interface IMellowVault {
    function grantRole(bytes32 role, address account) external;
    function hasRole(bytes32 role, address account) external view returns (bool);
}

/// @notice Shared scaffolding for the multi-protocol withdrawal-module fork tests.
///         Forks Ethereum mainnet at a fixed block, deploys a 2-of-2 Safe v1.5.0
///         (P2P + Edge), grants it `CALLER_ROLE` and `ALLOW_CALL_ROLE` on the
///         primeETH++ Mellow Subvault, and exposes helpers for whitelisting
///         calls in the Verifier and executing 2-of-2 / 1-of-2 Safe transactions.
///
///         The actual asset is dealt directly to the Subvault by the per-protocol
///         tests (`deal(asset, SUBVAULT, amount)`); the curator path that follows
///         (approve → supply → module-withdraw) is exercised against the live
///         protocol contracts on the fork.
abstract contract BaseFork is Test {
    // ---- mainnet pinned addresses (primeETH++ Mellow vault) ----
    uint256 internal constant FORK_BLOCK = 25025000;

    address internal constant VAULT = 0xd41f177Ec448476d287635CD3AE21457F94c2307;
    address internal constant SUBVAULT = 0x36DC14Eb359132380806867C584e9F03BE43d03D;
    address internal constant SUBVAULT_VERIFIER = 0xaba55f1026b59997cDefE53B5c3f6fB9926C75B2;
    address internal constant VAULT_ADMIN = 0x0Fb1fe5b41cBA3c01BBF48f73bC82b19f32b3053;

    address internal constant SAFE_SINGLETON_V1_5_0 = 0x41675C099F32341bf84BFc5382aF534df5C7461a;

    // ---- Mainnet asset literals (frequently used across tests) ----
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address internal constant DAI = 0x6B175474E89094C44Da98b954EedeAC495271d0F;
    address internal constant USDS = 0xdC035D45d973E3EC169d2276DDab16f1e407384F;
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;

    // ---- test actors ----
    uint256 internal constant P2P_PK = 0xA11CE;
    uint256 internal constant EDGE_PK = 0xB0B;
    address internal P2P;
    address internal EDGE;

    // ---- deployed in baseSetUp ----
    Safe internal safe;
    SafeProxyFactory internal factory;

    function _baseSetUp() internal {
        vm.createSelectFork(vm.envOr("MAINNET_RPC_URL", string("https://ethereum-rpc.publicnode.com")), FORK_BLOCK);

        P2P = vm.addr(P2P_PK);
        EDGE = vm.addr(EDGE_PK);
        vm.label(P2P, "P2P");
        vm.label(EDGE, "Edge");
        vm.label(VAULT, "Mellow.Vault");
        vm.label(SUBVAULT, "Mellow.Subvault");
        vm.label(SUBVAULT_VERIFIER, "Mellow.Verifier");
        vm.label(USDC, "USDC");
        vm.label(USDT, "USDT");
        vm.label(DAI, "DAI");
        vm.label(USDS, "USDS");

        // 1. Deploy a SafeProxyFactory in the test (the v1.5.0 singleton is already
        //    deployed on mainnet — the proxy delegatecalls to it).
        factory = new SafeProxyFactory();

        // 2. Initialise Safe with sorted [P2P, Edge] threshold 2.
        address[] memory owners = new address[](2);
        if (P2P < EDGE) {
            owners[0] = P2P;
            owners[1] = EDGE;
        } else {
            owners[0] = EDGE;
            owners[1] = P2P;
        }
        bytes memory init = abi.encodeCall(
            ISafe.setup, (owners, 2, address(0), bytes(""), address(0), address(0), 0, payable(address(0)))
        );
        SafeProxy proxy = factory.createProxyWithNonce(SAFE_SINGLETON_V1_5_0, init, 0);
        safe = Safe(payable(address(proxy)));
        vm.label(address(safe), "Safe");

        assertEq(safe.getThreshold(), 2);
        assertEq(safe.getOwners().length, 2);
    }

    // ----------------------------------------------------------
    // Mellow role + verifier helpers
    // ----------------------------------------------------------

    /// @notice Grant the Safe `CALLER_ROLE` and `ALLOW_CALL_ROLE` so it can drive the
    ///         Subvault and configure the Verifier.
    function _grantSafeCuratorRoles() internal {
        bytes32 CALLER_ROLE = IMellowVerifier(SUBVAULT_VERIFIER).CALLER_ROLE();
        bytes32 ALLOW_CALL_ROLE = IMellowVerifier(SUBVAULT_VERIFIER).ALLOW_CALL_ROLE();
        vm.startPrank(VAULT_ADMIN);
        IMellowVault(VAULT).grantRole(CALLER_ROLE, address(safe));
        IMellowVault(VAULT).grantRole(ALLOW_CALL_ROLE, address(safe));
        vm.stopPrank();

        assertTrue(IMellowVault(VAULT).hasRole(CALLER_ROLE, address(safe)));
        assertTrue(IMellowVault(VAULT).hasRole(ALLOW_CALL_ROLE, address(safe)));
    }

    /// @notice Whitelist a list of `(safe, target, selector)` triples in the Verifier
    ///         under ONCHAIN_COMPACT, via a 2-of-2 Safe transaction.
    function _whitelistCalls(IMellowVerifier.CompactCall[] memory calls) internal {
        _execSafeTx(
            SUBVAULT_VERIFIER,
            0,
            abi.encodeCall(IMellowVerifier.allowCalls, (calls)),
            Enum.Operation.Call,
            "verifier.allowCalls"
        );
    }

    /// @notice 2-of-2 enable a module on the Safe.
    function _enableModule(address module) internal {
        _execSafeTx(
            address(safe),
            0,
            abi.encodeCall(safe.enableModule, (module)),
            Enum.Operation.Call,
            "enableModule"
        );
        assertTrue(safe.isModuleEnabled(module), "module should be enabled");
    }

    // ----------------------------------------------------------
    // Subvault.call helpers (curator-side)
    // ----------------------------------------------------------

    /// @notice Wrap (`target`, value, innerData) as a `Subvault.call(...)` with
    ///         an empty ONCHAIN_COMPACT payload.
    function _wrapAsSubvaultCall(address target, uint256 value, bytes memory innerData)
        internal
        pure
        returns (bytes memory)
    {
        IMellowVerifier.VerificationPayload memory payload = IMellowVerifier.VerificationPayload({
            verificationType: IMellowVerifier.VerificationType.ONCHAIN_COMPACT,
            verificationData: "",
            proof: new bytes32[](0)
        });
        return abi.encodeCall(IMellowSubvault.call, (target, value, innerData, payload));
    }

    // ----------------------------------------------------------
    // Safe-tx execution: canonical 2-of-2, and Edge-submits-P2P-approveHash
    // ----------------------------------------------------------

    function _execSafeTx(address to, uint256 value, bytes memory data, Enum.Operation op, string memory label)
        internal
    {
        bytes32 txHash = safe.getTransactionHash(
            to, value, data, op, 0, 0, 0, address(0), payable(address(0)), safe.nonce()
        );
        bytes memory signatures = _packSignaturesEcdsa(txHash);
        bool ok = safe.execTransaction(
            to, value, data, op, 0, 0, 0, address(0), payable(address(0)), signatures
        );
        require(ok, string.concat("Safe tx failed: ", label));
    }

    /// @notice Edge submits, P2P pre-approves on-chain via `approveHash()`. The
    ///         signatures blob carries Edge's ECDSA + P2P's "approved-hash" sentinel.
    function _execSafeTxEdgeSubmitsP2PApproves(
        address to,
        uint256 value,
        bytes memory data,
        Enum.Operation op,
        string memory label
    ) internal {
        bytes32 txHash = safe.getTransactionHash(
            to, value, data, op, 0, 0, 0, address(0), payable(address(0)), safe.nonce()
        );
        vm.prank(P2P);
        safe.approveHash(txHash);
        assertEq(safe.approvedHashes(P2P, txHash), 1, "P2P approveHash recorded");

        bytes memory edgeSig = _ecdsaSign(EDGE_PK, txHash);
        bytes memory p2pApproved = _approvedHashSig(P2P);
        bytes memory signatures = (P2P < EDGE) ? bytes.concat(p2pApproved, edgeSig) : bytes.concat(edgeSig, p2pApproved);

        vm.prank(EDGE);
        bool ok = safe.execTransaction(
            to, value, data, op, 0, 0, 0, address(0), payable(address(0)), signatures
        );
        require(ok, string.concat("Edge-submitted Safe tx failed: ", label));
    }

    function _packSignaturesEcdsa(bytes32 dataHash) internal pure returns (bytes memory) {
        bytes memory s1 = _ecdsaSign(P2P_PK, dataHash);
        bytes memory s2 = _ecdsaSign(EDGE_PK, dataHash);
        return (vm.addr(P2P_PK) < vm.addr(EDGE_PK)) ? bytes.concat(s1, s2) : bytes.concat(s2, s1);
    }

    function _ecdsaSign(uint256 pk, bytes32 dataHash) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, dataHash);
        return abi.encodePacked(r, s, v);
    }

    function _approvedHashSig(address owner) internal pure returns (bytes memory) {
        bytes32 r = bytes32(uint256(uint160(owner)));
        bytes32 s = bytes32(0);
        uint8 v = 1;
        return abi.encodePacked(r, s, v);
    }

    // ----------------------------------------------------------
    // Curator routine: approve + supply via 2-of-2 (Edge submits, P2P approveHash)
    // ----------------------------------------------------------

    /// @notice 2-of-2 Subvault.call → `IERC20.approve(spender, max)`.
    ///         The verifier must already whitelist `(safe, asset, approve.selector)`.
    function _curatorApproveMax(address asset, address spender) internal {
        bytes memory innerData = abi.encodeCall(IERC20Min.approve, (spender, type(uint256).max));
        bytes memory outerData = _wrapAsSubvaultCall(asset, 0, innerData);
        _execSafeTxEdgeSubmitsP2PApproves(SUBVAULT, 0, outerData, Enum.Operation.Call, "subvault.call(asset.approve)");
    }
}
