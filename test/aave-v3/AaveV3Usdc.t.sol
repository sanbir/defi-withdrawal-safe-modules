// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {console2} from "forge-std/Test.sol";
import {Enum} from "safe-contracts/libraries/Enum.sol";

import {BaseFork, IERC20Min, IMellowVerifier} from "../BaseFork.t.sol";
import {AaveV3WithdrawalModule} from "../../src/aave-v3/AaveV3WithdrawalModule.sol";
import {IAaveV3Pool} from "../../src/interfaces/IAaveV3Pool.sol";

/// @notice End-to-end fork test for the `aave-v3:USDC` route.
///
/// Flow:
///   1. Deploy Safe + AaveV3WithdrawalModule(asset = USDC, target = Aave V3 Pool).
///   2. Grant Safe curator roles, whitelist supply/approve/withdraw selectors in the Verifier.
///   3. Enable module on Safe.
///   4. Deal 100,000 USDC directly to the Subvault (skipping the Mellow ETH-only deposit queue).
///   5. 2-of-2: Subvault.call → USDC.approve(Pool, max).
///   6. 2-of-2: Subvault.call → Pool.supply(USDC, amount, subvault, 0).
///      Subvault now holds aEthUSDC.
///   7. P2P alone (1-of-2): module.withdraw(max). USDC returned to Subvault.
contract AaveV3UsdcTest is BaseFork {
    address constant AAVE_V3_POOL = 0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2;
    address constant AUSDC = 0x98C23E9d8f34FEFb1B7BD6a91B7FF122F4e16F5c; // aEthUSDC

    AaveV3WithdrawalModule internal module;

    function setUp() public {
        _baseSetUp();
        vm.label(AAVE_V3_POOL, "Aave.V3.Pool");
        vm.label(AUSDC, "aEthUSDC");

        module = new AaveV3WithdrawalModule(address(safe), SUBVAULT, AAVE_V3_POOL, USDC);
        vm.label(address(module), "AaveV3WithdrawalModule.USDC");
    }

    function test_FullFlow_AaveV3Usdc() public {
        _grantSafeCuratorRoles();

        // Whitelist (Safe, USDC, approve), (Safe, Pool, supply), (Safe, Pool, withdraw)
        IMellowVerifier.CompactCall[] memory calls = new IMellowVerifier.CompactCall[](3);
        calls[0] = IMellowVerifier.CompactCall(address(safe), USDC, IERC20Min.approve.selector);
        calls[1] = IMellowVerifier.CompactCall(address(safe), AAVE_V3_POOL, IAaveV3Pool.supply.selector);
        calls[2] = IMellowVerifier.CompactCall(address(safe), AAVE_V3_POOL, IAaveV3Pool.withdraw.selector);
        _whitelistCalls(calls);

        _enableModule(address(module));

        // Seed Subvault with USDC (USDC has the standard storage slot pattern; deal works).
        uint256 supplyAmount = 100_000e6;
        deal(USDC, SUBVAULT, supplyAmount);
        assertEq(IERC20Min(USDC).balanceOf(SUBVAULT), supplyAmount, "subvault funded with USDC");

        // 2-of-2: approve Pool to spend USDC from Subvault.
        _curatorApproveMax(USDC, AAVE_V3_POOL);

        // 2-of-2: supply USDC to Aave V3.
        bytes memory supplyInner = abi.encodeCall(IAaveV3Pool.supply, (USDC, supplyAmount, SUBVAULT, 0));
        bytes memory supplyOuter = _wrapAsSubvaultCall(AAVE_V3_POOL, 0, supplyInner);
        _execSafeTxEdgeSubmitsP2PApproves(
            SUBVAULT, 0, supplyOuter, Enum.Operation.Call, "subvault.call(Aave.supply USDC)"
        );

        uint256 aTokenBalance = IERC20Min(AUSDC).balanceOf(SUBVAULT);
        assertGe(aTokenBalance, supplyAmount - 1, "subvault should hold ~aEthUSDC");
        assertLe(IERC20Min(USDC).balanceOf(SUBVAULT), 1, "Subvault USDC should be deployed");
        console2.log("Subvault aEthUSDC after supply:", aTokenBalance);

        // 1-of-2 P2P-only emergency withdrawal via module.
        uint256 usdcBefore = IERC20Min(USDC).balanceOf(SUBVAULT);
        vm.prank(P2P);
        uint256 returned = module.withdraw(type(uint256).max);

        uint256 usdcAfter = IERC20Min(USDC).balanceOf(SUBVAULT);
        uint256 aTokenAfter = IERC20Min(AUSDC).balanceOf(SUBVAULT);

        assertGt(returned, 0, "module reported non-zero withdrawal");
        assertEq(usdcAfter - usdcBefore, returned, "USDC delta = module-reported amount");
        assertGe(returned, supplyAmount - 2, "withdrew ~all originally supplied (Aave index rounding <= 2 wei)");
        assertLe(aTokenAfter, 1, "aEthUSDC ~ 0 after max withdrawal");

        console2.log("Subvault USDC after withdrawal:", usdcAfter);
        console2.log("Subvault aEthUSDC after withdrawal:", aTokenAfter);
    }
}
