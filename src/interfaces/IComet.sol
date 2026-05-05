// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

/// @notice Minimal Compound V3 Comet surface used by CompoundV3WithdrawalModule.
/// @dev Mirrors the canonical Comet interface from Compound's `comet` repo:
///      https://github.com/compound-finance/comet/blob/main/contracts/CometMainInterface.sol
interface IComet {
    function supply(address asset, uint256 amount) external;
    function supplyTo(address dst, address asset, uint256 amount) external;

    function withdraw(address asset, uint256 amount) external;
    function withdrawTo(address to, address asset, uint256 amount) external;

    function baseToken() external view returns (address);
    function balanceOf(address account) external view returns (uint256);
}
