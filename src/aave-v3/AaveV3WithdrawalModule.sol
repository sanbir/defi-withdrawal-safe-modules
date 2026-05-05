// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {BaseWithdrawalModule} from "../base/BaseWithdrawalModule.sol";
import {IAaveV3Pool} from "../interfaces/IAaveV3Pool.sol";

/// @title AaveV3WithdrawalModule
/// @notice Safe v1.5 emergency-withdrawal module for Aave V3 (and forks with the
///         same `Pool.withdraw(asset, amount, to)` ABI, e.g. Sparklend).
///
///         `amount` is in UNDERLYING. Pass `type(uint256).max` to withdraw the full
///         aToken-backed position; Aave V3 interprets max as "full underlying balance".
///
///         The withdrawal `to` parameter is hardcoded to the bound Subvault, so a
///         compromised single Safe owner cannot redirect proceeds.
contract AaveV3WithdrawalModule is BaseWithdrawalModule {
    constructor(address safe_, address subvault_, address pool_, address asset_)
        BaseWithdrawalModule(safe_, subvault_, pool_, asset_)
    {}

    /// @return pool The Aave V3 (or fork) Pool address — alias for `target`.
    function pool() external view returns (address) {
        return target;
    }

    function _buildInnerCall(uint256 amount) internal view override returns (bytes memory) {
        return abi.encodeCall(IAaveV3Pool.withdraw, (asset, amount, subvault));
    }

    /// @notice The selector to whitelist in the Mellow Verifier under ONCHAIN_COMPACT.
    function innerSelector() external pure returns (bytes4) {
        return IAaveV3Pool.withdraw.selector;
    }
}
