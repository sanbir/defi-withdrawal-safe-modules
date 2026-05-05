// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {Erc4626WithdrawalModule} from "../base/Erc4626WithdrawalModule.sol";

/// @title FluidLendWithdrawalModule
/// @notice Withdrawal module for Fluid Lend fTokens (ERC-4626).
///         Verified against `fluid/fluid-contracts-public/contracts/protocols/lending/fToken/main.sol`:
///           - `redeem(shares, receiver, owner)` — `shares == type(uint256).max` redeems full balance.
///
///         Mainnet routes:
///           - fUSDC = 0x9Fb7b4477576Fe5B32be4C1843aFB1e55F251B33 (asset = USDC)
///           - fUSDT = 0x5C20B550819128074FD538Edf79791733ccEdd18 (asset = USDT)
contract FluidLendWithdrawalModule is Erc4626WithdrawalModule {
    constructor(address safe_, address subvault_, address fToken_, address asset_)
        Erc4626WithdrawalModule(safe_, subvault_, fToken_, asset_)
    {}
}
