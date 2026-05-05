// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {Erc4626WithdrawalModule} from "../base/Erc4626WithdrawalModule.sol";

/// @title MorphoVaultWithdrawalModule
/// @notice Withdrawal module for any MetaMorpho ERC-4626 vault.
///         Verified against `morpho/metamorpho/src/MetaMorpho.sol`:
///           - `redeem(uint256 shares, address receiver, address owner)`
///           - `withdraw(uint256 assets, address receiver, address owner)`
///
///         Routes covered (Ethereum mainnet):
///           - Steakhouse USDC   = 0xBeEf01735C132Ada46AA9aA4c54623cAA92A64CB (asset = USDC)
///           - Steakhouse USDT   = 0xbEef047a543E45807105E51A8BBEFCc5950fcfBa (asset = USDT)
///           - Gauntlet USDC Prime = 0xdd0F28e19C1780eB6396170735D45153D261490d (asset = USDC)
///           - Gauntlet USDC Core  = 0x8eB67A509616cd6A7c1B3c8C21D48FF57df3d458 (asset = USDC)
contract MorphoVaultWithdrawalModule is Erc4626WithdrawalModule {
    constructor(address safe_, address subvault_, address metaMorphoVault_, address asset_)
        Erc4626WithdrawalModule(safe_, subvault_, metaMorphoVault_, asset_)
    {}
}
