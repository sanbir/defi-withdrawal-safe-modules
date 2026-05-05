// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {console2} from "forge-std/Test.sol";
import {Enum} from "safe-contracts/libraries/Enum.sol";

import {BaseFork, IERC20Min, IMellowVerifier} from "../BaseFork.t.sol";
import {SparklendWithdrawalModule} from "../../src/sparklend/SparklendWithdrawalModule.sol";
import {IAaveV3Pool} from "../../src/interfaces/IAaveV3Pool.sol";

/// @notice Fork tests for Sparklend routes:
///   - sparklend:USDS  (asset = USDS)
///   - sparklend:USDT  (asset = USDT)
///   - spark-savings:USDT  — the spUSDT contract is itself a Sparklend AToken,
///                           so the module exit path is the SAME as sparklend:USDT.
///                           One module instance covers both routes.
///
/// Each test:
///   1. Deploy module bound to (Safe, Subvault, Sparklend Pool, asset).
///   2. Grant Safe curator roles, whitelist approve/supply/withdraw.
///   3. Enable module on Safe.
///   4. Deal asset directly to Subvault.
///   5. 2-of-2 approve + supply.
///   6. P2P-only module.withdraw(max).
contract SparklendTest is BaseFork {
    address constant SPARKLEND_POOL = 0xC13e21B648A5Ee794902342038FF3aDAB66BE987;
    // Sparklend ATokens (verified via Pool.getReserveData on the fork)
    address constant SP_USDS = 0xC02aB1A5eaA8d1B114EF786D9bde108cD4364359;
    address constant SP_USDT = 0xe7dF13b8e3d6740fe17CBE928C7334243d86c92f; // a.k.a. "spUSDT"

    function setUp() public {
        _baseSetUp();
        vm.label(SPARKLEND_POOL, "Sparklend.Pool");
        vm.label(SP_USDS, "spUSDS");
        vm.label(SP_USDT, "spUSDT");
    }

    function test_FullFlow_SparklendUsds() public {
        _runRoute({
            asset: USDS,
            spToken: SP_USDS,
            label: "Sparklend.USDS",
            // 100k USDS — USDS uses 18 decimals
            supplyAmount: 100_000e18
        });
    }

    function test_FullFlow_SparklendUsdt() public {
        _runRoute({asset: USDT, spToken: SP_USDT, label: "Sparklend.USDT", supplyAmount: 100_000e6});
    }

    /// @notice spark-savings:USDT route is identical to sparklend:USDT — verify
    ///         the same module covers it under the rebalancer's separate label.
    function test_FullFlow_SparkSavingsUsdt_isSparklend() public {
        _runRoute({asset: USDT, spToken: SP_USDT, label: "SparkSavings.USDT", supplyAmount: 100_000e6});
    }

    function _runRoute(address asset, address spToken, string memory label, uint256 supplyAmount) internal {
        SparklendWithdrawalModule module = new SparklendWithdrawalModule(address(safe), SUBVAULT, SPARKLEND_POOL, asset);
        vm.label(address(module), string.concat("SparklendWithdrawalModule.", label));

        _grantSafeCuratorRoles();

        IMellowVerifier.CompactCall[] memory calls = new IMellowVerifier.CompactCall[](3);
        calls[0] = IMellowVerifier.CompactCall(address(safe), asset, IERC20Min.approve.selector);
        calls[1] = IMellowVerifier.CompactCall(address(safe), SPARKLEND_POOL, IAaveV3Pool.supply.selector);
        calls[2] = IMellowVerifier.CompactCall(address(safe), SPARKLEND_POOL, IAaveV3Pool.withdraw.selector);
        _whitelistCalls(calls);

        _enableModule(address(module));

        deal(asset, SUBVAULT, supplyAmount);
        assertEq(IERC20Min(asset).balanceOf(SUBVAULT), supplyAmount, "Subvault funded");

        _curatorApproveMax(asset, SPARKLEND_POOL);

        bytes memory supplyInner = abi.encodeCall(IAaveV3Pool.supply, (asset, supplyAmount, SUBVAULT, 0));
        bytes memory supplyOuter = _wrapAsSubvaultCall(SPARKLEND_POOL, 0, supplyInner);
        _execSafeTxEdgeSubmitsP2PApproves(
            SUBVAULT, 0, supplyOuter, Enum.Operation.Call, string.concat("Sparklend.supply ", label)
        );

        uint256 spBalance = IERC20Min(spToken).balanceOf(SUBVAULT);
        assertGe(spBalance, supplyAmount - 1, "Subvault holds ~spToken");
        console2.log(string.concat("Subvault spToken after supply (", label, "):"), spBalance);

        uint256 assetBefore = IERC20Min(asset).balanceOf(SUBVAULT);
        vm.prank(P2P);
        uint256 returned = module.withdraw(type(uint256).max);
        uint256 assetAfter = IERC20Min(asset).balanceOf(SUBVAULT);
        uint256 spAfter = IERC20Min(spToken).balanceOf(SUBVAULT);

        assertGt(returned, 0, "non-zero withdrawal");
        assertEq(assetAfter - assetBefore, returned, "delta = reported");
        assertGe(returned, supplyAmount - 2, "withdrew ~all (rounding <= 2 wei)");
        assertLe(spAfter, 1, "spToken ~ 0");

        console2.log(string.concat("Subvault asset after withdrawal (", label, "):"), assetAfter);
        console2.log(string.concat("Subvault spToken after withdrawal (", label, "):"), spAfter);
    }
}
