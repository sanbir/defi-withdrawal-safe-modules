// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {console2} from "forge-std/Test.sol";
import {Enum} from "safe-contracts/libraries/Enum.sol";

import {BaseFork, IERC20Min, IMellowVerifier} from "../BaseFork.t.sol";
import {SkySavingsUsdsWithdrawalModule} from "../../src/sky/SkySavingsUsdsWithdrawalModule.sol";
import {SkyDsrWithdrawalModule} from "../../src/sky/SkyDsrWithdrawalModule.sol";
import {IERC4626Min} from "../../src/interfaces/IERC4626Min.sol";

/// @notice Fork tests for the Sky / MakerDAO routes:
///   - sky-savings:USDS  (sUSDS = 0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD)
///   - sky-dsr:DAI       (sDAI  = 0x83F20F44975D03b1b09e64809B757c47f942BEeA)
contract SkyTest is BaseFork {
    address constant SUSDS = 0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD;
    address constant SDAI = 0x83F20F44975D03b1b09e64809B757c47f942BEeA;

    function setUp() public {
        _baseSetUp();
        vm.label(SUSDS, "sUSDS");
        vm.label(SDAI, "sDAI");
    }

    function test_FullFlow_SkySavingsUsds() public {
        SkySavingsUsdsWithdrawalModule module =
            new SkySavingsUsdsWithdrawalModule(address(safe), SUBVAULT, SUSDS, USDS);
        _runErc4626Route({
            module: address(module),
            asset: USDS,
            vault: SUSDS,
            label: "Sky.Savings.USDS",
            supplyAmount: 100_000e18
        });
    }

    function test_FullFlow_SkyDsrDai() public {
        SkyDsrWithdrawalModule module = new SkyDsrWithdrawalModule(address(safe), SUBVAULT, SDAI, DAI);
        _runErc4626Route({
            module: address(module),
            asset: DAI,
            vault: SDAI,
            label: "Sky.DSR.DAI",
            supplyAmount: 100_000e18
        });
    }

    /// @dev Shared ERC-4626 supply→redeem flow used by Sky / Spark Savings / Fluid / Morpho tests.
    function _runErc4626Route(
        address module,
        address asset,
        address vault,
        string memory label,
        uint256 supplyAmount
    ) internal {
        vm.label(module, string.concat("Module.", label));

        _grantSafeCuratorRoles();

        // Three calls: approve underlying to vault, deposit, redeem.
        IMellowVerifier.CompactCall[] memory calls = new IMellowVerifier.CompactCall[](3);
        calls[0] = IMellowVerifier.CompactCall(address(safe), asset, IERC20Min.approve.selector);
        calls[1] = IMellowVerifier.CompactCall(address(safe), vault, bytes4(keccak256("deposit(uint256,address)")));
        calls[2] = IMellowVerifier.CompactCall(address(safe), vault, IERC4626Min.redeem.selector);
        _whitelistCalls(calls);

        // Enable module on Safe (2-of-2)
        _execSafeTx(
            address(safe),
            0,
            abi.encodeCall(safe.enableModule, (module)),
            Enum.Operation.Call,
            "enableModule"
        );

        deal(asset, SUBVAULT, supplyAmount);

        _curatorApproveMax(asset, vault);

        // 2-of-2 supply via ERC4626.deposit(assets, receiver=Subvault)
        bytes memory depositInner = abi.encodeWithSignature("deposit(uint256,address)", supplyAmount, SUBVAULT);
        bytes memory depositOuter = _wrapAsSubvaultCall(vault, 0, depositInner);
        _execSafeTxEdgeSubmitsP2PApproves(
            SUBVAULT, 0, depositOuter, Enum.Operation.Call, string.concat("ERC4626.deposit ", label)
        );

        uint256 sharesAfterDeposit = IERC20Min(vault).balanceOf(SUBVAULT);
        assertGt(sharesAfterDeposit, 0, "Subvault received shares");
        assertLe(IERC20Min(asset).balanceOf(SUBVAULT), 1, "Subvault asset deployed");
        console2.log(string.concat("Subvault shares after deposit (", label, "):"), sharesAfterDeposit);

        // 1-of-2 P2P-only redeem via module.
        uint256 assetBefore = IERC20Min(asset).balanceOf(SUBVAULT);
        vm.prank(P2P);
        (bool ok, bytes memory ret) =
            module.call(abi.encodeWithSignature("withdrawAll()"));
        require(ok, "module.withdrawAll() failed");
        uint256 returned = abi.decode(ret, (uint256));
        uint256 assetAfter = IERC20Min(asset).balanceOf(SUBVAULT);
        uint256 sharesAfter = IERC20Min(vault).balanceOf(SUBVAULT);

        assertGt(returned, 0, "non-zero withdrawal");
        assertEq(assetAfter - assetBefore, returned, "asset delta = module-reported amount");
        // ERC4626 share-to-asset conversion: redeem(balanceOf) returns previewRedeem(balanceOf) which
        // is at most off by tiny rounding. Allow up to 2 wei drift relative to original supply.
        assertGe(
            returned, supplyAmount > 2 ? supplyAmount - 2 : 0, "redeem returned ~all originally supplied"
        );
        assertEq(sharesAfter, 0, "all shares redeemed");

        console2.log(string.concat("Subvault asset after redeem (", label, "):"), assetAfter);
        console2.log(string.concat("Subvault shares after redeem (", label, "):"), sharesAfter);
    }
}
