// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

/// @notice Minimal slice of EIP-4626 used by Erc4626WithdrawalModule.
/// @dev See EIP-4626. The vaults this module targets (sUSDS, sDAI, Spark Savings,
///      Fluid fTokens, MetaMorpho) all implement these signatures verbatim.
interface IERC4626Min {
    function asset() external view returns (address);
    function balanceOf(address account) external view returns (uint256);
    function totalAssets() external view returns (uint256);

    function withdraw(uint256 assets, address receiver, address owner) external returns (uint256 shares);
    function redeem(uint256 shares, address receiver, address owner) external returns (uint256 assets);

    function previewRedeem(uint256 shares) external view returns (uint256 assets);
    function previewWithdraw(uint256 assets) external view returns (uint256 shares);
    function maxRedeem(address owner) external view returns (uint256);
    function maxWithdraw(address owner) external view returns (uint256);
}
