// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {Enum} from "safe-contracts/libraries/Enum.sol";
import {IModuleManager} from "safe-contracts/interfaces/IModuleManager.sol";
import {IOwnerManager} from "safe-contracts/interfaces/IOwnerManager.sol";

import {IAaveV3Pool} from "./interfaces/IAaveV3Pool.sol";
import {IMellowSubvault, IMellowVerifier} from "./interfaces/IMellowSubvault.sol";

/// @title AaveV3WithdrawalModule
/// @notice Safe v1.5 module that lets ANY current Safe owner trigger a 1-of-N
///         withdrawal of `asset` from Aave V3 back into the bound Mellow Subvault.
///
/// @dev    Hardcoded immutables at construction:
///           - safe   : the Safe whose `execTransactionFromModule` we drive
///           - subvault: the Mellow Subvault that holds the Aave position; receives the funds back
///           - pool   : the Aave V3 Pool
///           - asset  : the underlying asset withdrawn from Aave (e.g. wstETH)
///
///         The module is intentionally narrow:
///           - operation is hardcoded to Call (no DelegateCall)
///           - value forwarded is 0
///           - target is hardcoded to `subvault`
///           - inner selector is hardcoded to `IAaveV3Pool.withdraw`
///           - inner `to` (withdrawal receiver) is hardcoded to `subvault`
///                (preserves Mellow accounting; the Subvault — not the Safe — owns the position)
///           - the verification payload is built on-chain with `ONCHAIN_COMPACT`,
///             so the Mellow Verifier must whitelist `(safe, pool, withdraw.selector)`
///             via `verifier.allowCalls(...)`.
///
///         The module CANNOT:
///           - supply / approve / transfer / borrow on Aave or anywhere else
///           - call any function on the Subvault other than `call(...)` shaped exactly as a withdrawal
///           - change Safe owners, threshold, modules, guards, or the fallback handler
///           - move funds anywhere other than back to the Subvault.
///
///         Authorization model:
///           Caller MUST be a current owner of the Safe at the time of the call.
///           Owner rotations on the Safe are picked up automatically (live read).
contract AaveV3WithdrawalModule {
    /// @notice The Safe whose owners may invoke this module.
    address public immutable safe;

    /// @notice The Mellow Subvault that holds the Aave position.
    address public immutable subvault;

    /// @notice The Aave V3 Pool routed through.
    address public immutable pool;

    /// @notice The underlying asset withdrawn from Aave back into the Subvault.
    address public immutable asset;

    /// @notice Emitted on every successful Aave withdrawal triggered by this module.
    /// @param caller The Safe owner that invoked the module.
    /// @param requestedAmount The amount the caller requested to withdraw (may be `type(uint256).max`).
    /// @param withdrawnAmount The amount Aave actually returned to the Subvault.
    event AaveWithdrawalExecuted(address indexed caller, uint256 requestedAmount, uint256 withdrawnAmount);

    error NotSafeOwner(address caller);
    error ZeroAddress();
    error ZeroAmount();
    error WithdrawalNotAllowedByVerifier();
    error SafeExecutionFailed();
    error UnexpectedReturnDataLength();

    constructor(address safe_, address subvault_, address pool_, address asset_) {
        if (safe_ == address(0) || subvault_ == address(0) || pool_ == address(0) || asset_ == address(0)) {
            revert ZeroAddress();
        }
        safe = safe_;
        subvault = subvault_;
        pool = pool_;
        asset = asset_;
    }

    /// @notice Withdraw `amount` of `asset` from Aave V3 back into the Subvault.
    /// @dev    Pass `type(uint256).max` to withdraw the full position. Aave interprets max
    ///         as "withdraw the entire underlying balance" of the Subvault's aToken position.
    /// @param  amount Amount to withdraw, or `type(uint256).max`.
    /// @return withdrawnAmount The amount returned by Aave to the Subvault.
    function withdrawFromAave(uint256 amount) external returns (uint256 withdrawnAmount) {
        if (amount == 0) {
            revert ZeroAmount();
        }
        if (!IOwnerManager(safe).isOwner(msg.sender)) {
            revert NotSafeOwner(msg.sender);
        }

        // 1. Build inner call: pool.withdraw(asset, amount, subvault) — receiver is the subvault
        bytes memory innerData = abi.encodeCall(IAaveV3Pool.withdraw, (asset, amount, subvault));

        // 2. Sanity-check that the Mellow Verifier already whitelists the curator path under
        //    ONCHAIN_COMPACT. We check (safe, pool, withdraw.selector). Failing here gives a
        //    clearer error than reverting deep inside Subvault.call -> Verifier.
        address verifier = IMellowSubvault(subvault).verifier();
        if (!IMellowVerifier(verifier).isAllowedCall(safe, pool, innerData)) {
            revert WithdrawalNotAllowedByVerifier();
        }

        // 3. Build empty ONCHAIN_COMPACT payload (the verifier consults its on-chain allowlist).
        IMellowVerifier.VerificationPayload memory payload = IMellowVerifier.VerificationPayload({
            verificationType: IMellowVerifier.VerificationType.ONCHAIN_COMPACT,
            verificationData: "",
            proof: new bytes32[](0)
        });

        // 4. Build outer call: Subvault.call(pool, 0, innerData, payload).
        bytes memory outerData = abi.encodeCall(IMellowSubvault.call, (pool, 0, innerData, payload));

        // 5. Drive the Safe to execute the call (operation = Call, value = 0).
        (bool success, bytes memory returnData) = IModuleManager(safe).execTransactionFromModuleReturnData(
            subvault, 0, outerData, Enum.Operation.Call
        );
        if (!success) {
            // Bubble the inner revert reason if any.
            if (returnData.length == 0) {
                revert SafeExecutionFailed();
            }
            assembly ("memory-safe") {
                revert(add(returnData, 0x20), mload(returnData))
            }
        }

        // 6. Decode return: outerData returns ABI-encoded `bytes` (the response of `Subvault.call`),
        //    which itself is the ABI-encoded `uint256` returned by Aave's withdraw.
        if (returnData.length < 32) {
            revert UnexpectedReturnDataLength();
        }
        bytes memory subvaultResponse = abi.decode(returnData, (bytes));
        if (subvaultResponse.length < 32) {
            revert UnexpectedReturnDataLength();
        }
        withdrawnAmount = abi.decode(subvaultResponse, (uint256));

        emit AaveWithdrawalExecuted(msg.sender, amount, withdrawnAmount);
    }

    /// @notice View helper: the inner Aave withdrawal calldata this module would build for `amount`.
    /// @dev    Useful to pre-register `(safe, pool, withdraw.selector)` in the Mellow Verifier
    ///         under ONCHAIN_COMPACT.
    function aaveWithdrawSelector() external pure returns (bytes4) {
        return IAaveV3Pool.withdraw.selector;
    }
}
