// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {console2} from "forge-std/Test.sol";
import {Enum} from "safe-contracts/libraries/Enum.sol";

import {BaseFork, IERC20Min, IMellowVerifier} from "../BaseFork.t.sol";
import {FluidLendWithdrawalModule} from "../../src/fluid/FluidLendWithdrawalModule.sol";
import {IERC4626Min} from "../../src/interfaces/IERC4626Min.sol";

/// @notice Fork tests for Fluid Lend routes (ERC-4626 fTokens):
///   - fluid-lend:USDC  (fUSDC = 0x9Fb7b4477576Fe5B32be4C1843aFB1e55F251B33)
///   - fluid-lend:USDT  (fUSDT = 0xADc234a4e90E2045f353F5d4fCdE66144d23b458)
contract FluidLendTest is BaseFork {
    address constant F_USDC = 0x9Fb7b4477576Fe5B32be4C1843aFB1e55F251B33;
    // Note: there's an older deprecated fUSDT proxy at 0xADc234a4e90E2045f353F5d4fCdE66144d23b458
    // whose ERC4626 functions revert; the live Fluid USDT lending market is at 0x5c20...
    address constant F_USDT = 0x5C20B550819128074FD538Edf79791733ccEdd18;

    function setUp() public {
        _baseSetUp();
        vm.label(F_USDC, "fUSDC");
        vm.label(F_USDT, "fUSDT");
    }

    function test_FullFlow_FluidLendUsdc() public {
        _runRoute({asset: USDC, fToken: F_USDC, label: "Fluid.USDC", supplyAmount: 100_000e6});
    }

    function test_FullFlow_FluidLendUsdt() public {
        _runRoute({asset: USDT, fToken: F_USDT, label: "Fluid.USDT", supplyAmount: 100_000e6});
    }

    function _runRoute(address asset, address fToken, string memory label, uint256 supplyAmount) internal {
        FluidLendWithdrawalModule module = new FluidLendWithdrawalModule(address(safe), SUBVAULT, fToken, asset);
        vm.label(address(module), string.concat("FluidLendWithdrawalModule.", label));

        _grantSafeCuratorRoles();

        IMellowVerifier.CompactCall[] memory calls = new IMellowVerifier.CompactCall[](3);
        calls[0] = IMellowVerifier.CompactCall(address(safe), asset, IERC20Min.approve.selector);
        calls[1] = IMellowVerifier.CompactCall(address(safe), fToken, bytes4(keccak256("deposit(uint256,address)")));
        calls[2] = IMellowVerifier.CompactCall(address(safe), fToken, IERC4626Min.redeem.selector);
        _whitelistCalls(calls);

        _enableModule(address(module));

        deal(asset, SUBVAULT, supplyAmount);

        _curatorApproveMax(asset, fToken);

        bytes memory depositInner = abi.encodeWithSignature("deposit(uint256,address)", supplyAmount, SUBVAULT);
        bytes memory depositOuter = _wrapAsSubvaultCall(fToken, 0, depositInner);
        _execSafeTxEdgeSubmitsP2PApproves(
            SUBVAULT, 0, depositOuter, Enum.Operation.Call, string.concat("Fluid.deposit ", label)
        );

        uint256 shares = IERC20Min(fToken).balanceOf(SUBVAULT);
        assertGt(shares, 0, "Subvault received fToken shares");
        assertLe(IERC20Min(asset).balanceOf(SUBVAULT), 1, "Subvault asset deployed");
        console2.log(string.concat("Subvault fToken after deposit (", label, "):"), shares);

        uint256 assetBefore = IERC20Min(asset).balanceOf(SUBVAULT);
        vm.prank(P2P);
        uint256 returned = module.withdraw(type(uint256).max);
        uint256 assetAfter = IERC20Min(asset).balanceOf(SUBVAULT);
        uint256 sharesAfter = IERC20Min(fToken).balanceOf(SUBVAULT);

        assertGt(returned, 0, "non-zero withdrawal");
        assertEq(assetAfter - assetBefore, returned, "asset delta = module-reported");
        // Fluid fTokens use exchange-rate based accounting; tiny rounding allowed.
        assertGe(returned, supplyAmount - 2, "redeem returned ~all originally supplied");
        assertEq(sharesAfter, 0, "all shares redeemed");

        console2.log(string.concat("Subvault asset after redeem (", label, "):"), assetAfter);
    }
}
