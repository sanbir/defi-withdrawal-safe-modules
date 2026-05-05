// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {BaseWithdrawalModule} from "../base/BaseWithdrawalModule.sol";
import {IComet} from "../interfaces/IComet.sol";

/// @title CompoundV3WithdrawalModule
/// @notice Safe v1.5 emergency-withdrawal module for Compound V3 Comet markets
///         (cUSDCv3, cUSDTv3, etc.).
///
///         Uses `Comet.withdrawTo(to, asset, amount)` so the recipient (the bound
///         Subvault) is pinned in calldata — a compromised single Safe owner cannot
///         redirect proceeds.
///
///         `amount` is in UNDERLYING. Pass `type(uint256).max` for full balance —
///         Comet interprets max as "the entire base balance of the caller".
///
///         Mainnet markets:
///           - cUSDCv3 = 0xc3d688B66703497DAA19211EEdff47f25384cdc3 (base = USDC)
///           - cUSDTv3 = 0x3Afdc9BCA9213A35503b077a6072F3D0d5AB0840 (base = USDT)
contract CompoundV3WithdrawalModule is BaseWithdrawalModule {
    constructor(address safe_, address subvault_, address comet_, address asset_)
        BaseWithdrawalModule(safe_, subvault_, comet_, asset_)
    {}

    /// @return comet The Comet market address — alias for `target`.
    function comet() external view returns (address) {
        return target;
    }

    function _buildInnerCall(uint256 amount) internal view override returns (bytes memory) {
        return abi.encodeCall(IComet.withdrawTo, (subvault, asset, amount));
    }

    /// @notice The selector to whitelist in the Mellow Verifier under ONCHAIN_COMPACT.
    function innerSelector() external pure returns (bytes4) {
        return IComet.withdrawTo.selector;
    }
}
