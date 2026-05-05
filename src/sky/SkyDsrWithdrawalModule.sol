// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {Erc4626WithdrawalModule} from "../base/Erc4626WithdrawalModule.sol";

/// @title SkyDsrWithdrawalModule
/// @notice Withdrawal module for the Sky DSR vault (sDAI / SavingsDai).
///         Mainnet sDAI = 0x83F20F44975D03b1b09e64809B757c47f942BEeA (asset = DAI).
///         sDAI implements ERC-4626 — `redeem(shares, receiver, owner)` is the
///         canonical exit (verified against `sky/sdai/src/SavingsDai.sol`).
contract SkyDsrWithdrawalModule is Erc4626WithdrawalModule {
    constructor(address safe_, address subvault_, address sDAI_, address DAI_)
        Erc4626WithdrawalModule(safe_, subvault_, sDAI_, DAI_)
    {}
}
