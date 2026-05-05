// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {BaseWithdrawalModule} from "./BaseWithdrawalModule.sol";
import {IERC4626Min} from "../interfaces/IERC4626Min.sol";

/// @title Erc4626WithdrawalModule
/// @notice Concrete `BaseWithdrawalModule` for any standard ERC-4626 vault.
/// @dev    Used directly OR extended by per-protocol named subclasses (Sky / Spark /
///         Fluid / Morpho) for audit clarity.
///
///         `amount` semantics:
///           - `amount == type(uint256).max` → redeem the Subvault's full share balance.
///           - `amount == specific` → redeem that many SHARES (not underlying).
///
///         The receiver and owner of `redeem` are both pinned to the Subvault;
///         a Safe owner cannot redirect proceeds.
contract Erc4626WithdrawalModule is BaseWithdrawalModule {
    constructor(address safe_, address subvault_, address vault_, address asset_)
        BaseWithdrawalModule(safe_, subvault_, vault_, asset_)
    {}

    function _buildInnerCall(uint256 amount) internal view virtual override returns (bytes memory) {
        uint256 shares = amount == type(uint256).max ? IERC4626Min(target).balanceOf(subvault) : amount;
        return abi.encodeCall(IERC4626Min.redeem, (shares, subvault, subvault));
    }

    /// @notice The selector of the inner call. Useful for whitelisting the route
    ///         in the Mellow Verifier with `verifier.allowCalls((safe, vault, selector))`.
    function innerSelector() external pure returns (bytes4) {
        return IERC4626Min.redeem.selector;
    }
}
