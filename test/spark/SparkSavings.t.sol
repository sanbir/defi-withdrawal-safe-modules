// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {console2} from "forge-std/Test.sol";
import {Enum} from "safe-contracts/libraries/Enum.sol";

import {BaseFork, IERC20Min, IMellowVerifier} from "../BaseFork.t.sol";
import {SparkSavingsWithdrawalModule} from "../../src/spark/SparkSavingsWithdrawalModule.sol";
import {Erc4626WithdrawalModule} from "../../src/base/Erc4626WithdrawalModule.sol";
import {IERC4626Min} from "../../src/interfaces/IERC4626Min.sol";

/// @notice Fork test for `spark-savings:USDC`.
///         sUSDC (0xBc65ad17c5C0a2A4D159fa5a503f4992c7B545FE) is the live Spark
///         Vaults V1 ERC-4626 wrapper around USDC.
/// @dev    spark-savings:USDT is NOT covered here — that route's spUSDT is a
///         Sparklend AToken; see `test/sparklend/Sparklend.t.sol`.
contract SparkSavingsUsdcTest is BaseFork {
    address constant SUSDC = 0xBc65ad17c5C0a2A4D159fa5a503f4992c7B545FE;

    function setUp() public {
        _baseSetUp();
        vm.label(SUSDC, "Spark.sUSDC");
    }

    function test_FullFlow_SparkSavingsUsdc() public {
        SparkSavingsWithdrawalModule module =
            new SparkSavingsWithdrawalModule(address(safe), SUBVAULT, SUSDC, USDC);
        vm.label(address(module), "SparkSavingsWithdrawalModule.USDC");

        _grantSafeCuratorRoles();

        // Spark UsdcVault uses `deposit(uint256,address)` and `redeem(uint256,address,address)`.
        IMellowVerifier.CompactCall[] memory calls = new IMellowVerifier.CompactCall[](3);
        calls[0] = IMellowVerifier.CompactCall(address(safe), USDC, IERC20Min.approve.selector);
        calls[1] = IMellowVerifier.CompactCall(address(safe), SUSDC, bytes4(keccak256("deposit(uint256,address)")));
        calls[2] = IMellowVerifier.CompactCall(address(safe), SUSDC, IERC4626Min.redeem.selector);
        _whitelistCalls(calls);

        _enableModule(address(module));

        uint256 supplyAmount = 100_000e6;
        deal(USDC, SUBVAULT, supplyAmount);

        _curatorApproveMax(USDC, SUSDC);

        // 2-of-2 deposit
        bytes memory depositInner =
            abi.encodeWithSignature("deposit(uint256,address)", supplyAmount, SUBVAULT);
        bytes memory depositOuter = _wrapAsSubvaultCall(SUSDC, 0, depositInner);
        _execSafeTxEdgeSubmitsP2PApproves(
            SUBVAULT, 0, depositOuter, Enum.Operation.Call, "Spark.sUSDC.deposit"
        );

        uint256 shares = IERC20Min(SUSDC).balanceOf(SUBVAULT);
        assertGt(shares, 0, "Subvault received Spark sUSDC shares");
        assertLe(IERC20Min(USDC).balanceOf(SUBVAULT), 1, "Subvault USDC deployed");
        console2.log("Subvault sUSDC after deposit:", shares);

        // 1-of-2 P2P-only redeem via module.
        uint256 usdcBefore = IERC20Min(USDC).balanceOf(SUBVAULT);
        vm.prank(P2P);
        uint256 returned = module.withdraw(type(uint256).max);
        uint256 usdcAfter = IERC20Min(USDC).balanceOf(SUBVAULT);
        uint256 sharesAfter = IERC20Min(SUSDC).balanceOf(SUBVAULT);

        assertGt(returned, 0, "non-zero withdrawal");
        assertEq(usdcAfter - usdcBefore, returned, "USDC delta = module-reported");
        assertGe(returned, supplyAmount - 2, "redeem returned ~all originally supplied");
        assertEq(sharesAfter, 0, "all shares redeemed");

        console2.log("Subvault USDC after redeem:", usdcAfter);
    }
}
