// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {Erc4626WithdrawalModule} from "../base/Erc4626WithdrawalModule.sol";

/// @title SkySavingsUsdsWithdrawalModule
/// @notice Withdrawal module for the Sky Savings USDS vault (sUSDS).
///         Mainnet sUSDS = 0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD (asset = USDS).
///         sUSDS is a standard ERC-4626 wrapper — `redeem(shares, receiver, owner)`
///         is the canonical exit.
contract SkySavingsUsdsWithdrawalModule is Erc4626WithdrawalModule {
    constructor(address safe_, address subvault_, address sUSDS_, address USDS_)
        Erc4626WithdrawalModule(safe_, subvault_, sUSDS_, USDS_)
    {}
}
