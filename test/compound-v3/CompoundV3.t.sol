// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {console2} from "forge-std/Test.sol";
import {Enum} from "safe-contracts/libraries/Enum.sol";

import {BaseFork, IERC20Min, IMellowVerifier} from "../BaseFork.t.sol";
import {CompoundV3WithdrawalModule} from "../../src/compound-v3/CompoundV3WithdrawalModule.sol";
import {IComet} from "../../src/interfaces/IComet.sol";

/// @notice Fork tests for Compound V3 routes:
///   - compound-v3:USDC  (cUSDCv3 = 0xc3d688B66703497DAA19211EEdff47f25384cdc3)
///   - compound-v3:USDT  (cUSDTv3 = 0x3Afdc9BCA9213A35503b077a6072F3D0d5AB0840)
///
/// Compound V3 specifics:
///   - `Comet.supply(asset, amount)` — supplier is `msg.sender` (= the Subvault).
///   - `Comet.withdrawTo(to, asset, amount)` — destination is constrained in calldata.
///   - The Comet itself is the cToken (no separate aToken contract). `balanceOf(account)`
///     returns the supplier's underlying-denominated balance.
contract CompoundV3Test is BaseFork {
    address constant COMET_USDC = 0xc3d688B66703497DAA19211EEdff47f25384cdc3;
    address constant COMET_USDT = 0x3Afdc9BCA9213A35503b077a6072F3D0d5AB0840;

    function setUp() public {
        _baseSetUp();
        vm.label(COMET_USDC, "cUSDCv3");
        vm.label(COMET_USDT, "cUSDTv3");
    }

    function test_FullFlow_CompoundV3Usdc() public {
        _runRoute({asset: USDC, comet: COMET_USDC, label: "Compound.USDC", supplyAmount: 100_000e6});
    }

    function test_FullFlow_CompoundV3Usdt() public {
        _runRoute({asset: USDT, comet: COMET_USDT, label: "Compound.USDT", supplyAmount: 100_000e6});
    }

    function _runRoute(address asset, address comet, string memory label, uint256 supplyAmount) internal {
        CompoundV3WithdrawalModule module = new CompoundV3WithdrawalModule(address(safe), SUBVAULT, comet, asset);
        vm.label(address(module), string.concat("CompoundV3WithdrawalModule.", label));

        _grantSafeCuratorRoles();

        // Whitelist (Safe, asset, approve), (Safe, comet, supply), (Safe, comet, withdrawTo)
        IMellowVerifier.CompactCall[] memory calls = new IMellowVerifier.CompactCall[](3);
        calls[0] = IMellowVerifier.CompactCall(address(safe), asset, IERC20Min.approve.selector);
        calls[1] = IMellowVerifier.CompactCall(address(safe), comet, IComet.supply.selector);
        calls[2] = IMellowVerifier.CompactCall(address(safe), comet, IComet.withdrawTo.selector);
        _whitelistCalls(calls);

        _enableModule(address(module));

        deal(asset, SUBVAULT, supplyAmount);

        _curatorApproveMax(asset, comet);

        bytes memory supplyInner = abi.encodeCall(IComet.supply, (asset, supplyAmount));
        bytes memory supplyOuter = _wrapAsSubvaultCall(comet, 0, supplyInner);
        _execSafeTxEdgeSubmitsP2PApproves(
            SUBVAULT, 0, supplyOuter, Enum.Operation.Call, string.concat("Comet.supply ", label)
        );

        uint256 cometBalance = IComet(comet).balanceOf(SUBVAULT);
        // Compound V3 may round at most ~1 wei when supplying.
        assertGe(cometBalance, supplyAmount - 1, "Subvault holds ~Comet supply position");
        assertLe(IERC20Min(asset).balanceOf(SUBVAULT), 1, "Subvault asset deployed");
        console2.log(string.concat("Subvault Comet balance after supply (", label, "):"), cometBalance);

        uint256 assetBefore = IERC20Min(asset).balanceOf(SUBVAULT);
        vm.prank(P2P);
        uint256 returned = module.withdraw(type(uint256).max);
        uint256 assetAfter = IERC20Min(asset).balanceOf(SUBVAULT);
        uint256 cometAfter = IComet(comet).balanceOf(SUBVAULT);

        assertGt(returned, 0, "non-zero withdrawal");
        assertEq(assetAfter - assetBefore, returned, "delta = reported");
        assertGe(returned, supplyAmount - 2, "withdrew ~all (rounding <= 2 wei)");
        assertLe(cometAfter, 1, "Comet balance ~ 0 after max withdrawal");

        console2.log(string.concat("Subvault asset after withdrawal (", label, "):"), assetAfter);
        console2.log(string.concat("Subvault Comet after withdrawal (", label, "):"), cometAfter);
    }
}
