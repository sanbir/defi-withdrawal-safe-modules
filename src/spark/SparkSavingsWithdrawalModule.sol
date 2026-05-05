// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {Erc4626WithdrawalModule} from "../base/Erc4626WithdrawalModule.sol";

/// @title SparkSavingsWithdrawalModule
/// @notice Withdrawal module for Spark Savings ERC-4626 vaults.
///         Mainnet sUSDC = 0xBc65ad17c5C0a2A4D159fa5a503f4992c7B545FE (asset = USDC).
///
/// @dev    spUSDT (Spark Savings USDT) is implemented as a Sparklend AToken, NOT
///         an ERC-4626 vault — exit it through `SparklendWithdrawalModule` with
///         the underlying USDT, not via this module.
contract SparkSavingsWithdrawalModule is Erc4626WithdrawalModule {
    constructor(address safe_, address subvault_, address sparkVault_, address asset_)
        Erc4626WithdrawalModule(safe_, subvault_, sparkVault_, asset_)
    {}
}
