// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {console2} from "forge-std/Test.sol";
import {Enum} from "safe-contracts/libraries/Enum.sol";

import {BaseFork, IERC20Min, IMellowVerifier} from "../BaseFork.t.sol";
import {MorphoVaultWithdrawalModule} from "../../src/morpho/MorphoVaultWithdrawalModule.sol";
import {IERC4626Min} from "../../src/interfaces/IERC4626Min.sol";

/// @notice Fork tests for MetaMorpho ERC-4626 vaults:
///   - morpho-steakhouse:USDC   (steakUSDC = 0xBeEf01735C132Ada46AA9aA4c54623cAA92A64CB)
///   - morpho-steakhouse:USDT   (steakUSDT = 0xbEef047a543E45807105E51A8BBEFCc5950fcfBa)
///   - morpho-gauntlet:USDC     (gtUSDC    = 0xdd0F28e19C1780eB6396170735D45153D261490d)
///   - morpho-gauntlet-core     (gtUSDCcore = 0x8eB67A509616cd6A7c1B3c8C21D48FF57df3d458)
///
/// All four are standard MetaMorpho instances; we use a single test contract
/// with one test function per route.
contract MorphoVaultTest is BaseFork {
    address constant STEAK_USDC = 0xBEEF01735c132Ada46AA9aA4c54623cAA92A64CB;
    address constant STEAK_USDT = 0xbEef047a543E45807105E51A8BBEFCc5950fcfBa;
    address constant GAUNTLET_USDC_PRIME = 0xdd0f28e19C1780eb6396170735D45153D261490d;
    address constant GAUNTLET_USDC_CORE = 0x8eB67A509616cd6A7c1B3c8C21D48FF57df3d458;

    function setUp() public {
        _baseSetUp();
        vm.label(STEAK_USDC, "steakUSDC");
        vm.label(STEAK_USDT, "steakUSDT");
        vm.label(GAUNTLET_USDC_PRIME, "gtUSDC");
        vm.label(GAUNTLET_USDC_CORE, "gtUSDCcore");
    }

    function test_FullFlow_SteakhouseUsdc() public {
        _runRoute({asset: USDC, vault: STEAK_USDC, label: "Steak.USDC", supplyAmount: 100_000e6});
    }

    function test_FullFlow_SteakhouseUsdt() public {
        _runRoute({asset: USDT, vault: STEAK_USDT, label: "Steak.USDT", supplyAmount: 100_000e6});
    }

    function test_FullFlow_GauntletUsdcPrime() public {
        _runRoute({asset: USDC, vault: GAUNTLET_USDC_PRIME, label: "Gauntlet.USDC", supplyAmount: 100_000e6});
    }

    function test_FullFlow_GauntletUsdcCore() public {
        _runRoute({asset: USDC, vault: GAUNTLET_USDC_CORE, label: "Gauntlet.USDCcore", supplyAmount: 100_000e6});
    }

    function _runRoute(address asset, address vault, string memory label, uint256 supplyAmount) internal {
        MorphoVaultWithdrawalModule module = new MorphoVaultWithdrawalModule(address(safe), SUBVAULT, vault, asset);
        vm.label(address(module), string.concat("MorphoVaultModule.", label));

        _grantSafeCuratorRoles();

        IMellowVerifier.CompactCall[] memory calls = new IMellowVerifier.CompactCall[](3);
        calls[0] = IMellowVerifier.CompactCall(address(safe), asset, IERC20Min.approve.selector);
        calls[1] = IMellowVerifier.CompactCall(address(safe), vault, bytes4(keccak256("deposit(uint256,address)")));
        calls[2] = IMellowVerifier.CompactCall(address(safe), vault, IERC4626Min.redeem.selector);
        _whitelistCalls(calls);

        _enableModule(address(module));

        deal(asset, SUBVAULT, supplyAmount);

        _curatorApproveMax(asset, vault);

        bytes memory depositInner = abi.encodeWithSignature("deposit(uint256,address)", supplyAmount, SUBVAULT);
        bytes memory depositOuter = _wrapAsSubvaultCall(vault, 0, depositInner);
        _execSafeTxEdgeSubmitsP2PApproves(
            SUBVAULT, 0, depositOuter, Enum.Operation.Call, string.concat("MetaMorpho.deposit ", label)
        );

        uint256 shares = IERC20Min(vault).balanceOf(SUBVAULT);
        assertGt(shares, 0, "Subvault received MetaMorpho shares");
        assertLe(IERC20Min(asset).balanceOf(SUBVAULT), 1, "Subvault asset deployed");
        console2.log(string.concat("Subvault MetaMorpho shares (", label, "):"), shares);

        uint256 assetBefore = IERC20Min(asset).balanceOf(SUBVAULT);
        vm.prank(P2P);
        uint256 returned = module.withdraw(type(uint256).max);
        uint256 assetAfter = IERC20Min(asset).balanceOf(SUBVAULT);
        uint256 sharesAfter = IERC20Min(vault).balanceOf(SUBVAULT);

        assertGt(returned, 0, "non-zero withdrawal");
        assertEq(assetAfter - assetBefore, returned, "asset delta = module-reported");
        // MetaMorpho redeems to underlying with possible 1-2 wei rounding
        assertGe(returned, supplyAmount - 2, "redeem returned ~all originally supplied");
        assertEq(sharesAfter, 0, "all shares redeemed");

        console2.log(string.concat("Subvault asset after redeem (", label, "):"), assetAfter);
    }
}
