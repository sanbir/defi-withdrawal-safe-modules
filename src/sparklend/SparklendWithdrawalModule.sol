// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {AaveV3WithdrawalModule} from "../aave-v3/AaveV3WithdrawalModule.sol";

/// @title SparklendWithdrawalModule
/// @notice Per-protocol named module for Sparklend (Aave V3 fork). Functionally
///         identical to `AaveV3WithdrawalModule` — the contract exists separately
///         purely for audit / runbook clarity (each enabled Safe module is bound
///         to one named protocol).
///
///         Mainnet Sparklend Pool: 0xC13e21B648A5Ee794902342038FF3aDAB66BE987
///
///         Routes covered by this contract:
///           - sparklend:USDS  (asset = 0xdC035D45d973E3EC169d2276DDab16f1e407384F)
///           - sparklend:USDT  (asset = 0xdAC17F958D2ee523a2206206994597C13D831ec7)
///           - spark-savings:USDT  (the Spark Savings spUSDT contract is itself a
///             Sparklend AToken; exiting the position is a Sparklend Pool.withdraw)
contract SparklendWithdrawalModule is AaveV3WithdrawalModule {
    constructor(address safe_, address subvault_, address sparkPool_, address asset_)
        AaveV3WithdrawalModule(safe_, subvault_, sparkPool_, asset_)
    {}
}
