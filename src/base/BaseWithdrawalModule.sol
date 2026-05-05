// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {Enum} from "safe-contracts/libraries/Enum.sol";
import {IModuleManager} from "safe-contracts/interfaces/IModuleManager.sol";
import {IOwnerManager} from "safe-contracts/interfaces/IOwnerManager.sol";

import {IMellowSubvault, IMellowVerifier} from "../interfaces/IMellowSubvault.sol";

interface IERC20Balance {
    function balanceOf(address account) external view returns (uint256);
}

/// @title BaseWithdrawalModule
/// @notice Abstract base for per-protocol Safe v1.5 emergency-withdrawal modules used by
///         the joint P2P + Edge curator Safe. Each concrete derived module is bound at
///         construction to ONE Safe + ONE Mellow Subvault + ONE protocol target +
///         ONE underlying asset.
///
///         Authorization model:
///           Caller MUST be a current owner of the Safe at the time of the call.
///           Owner rotations on the Safe are picked up automatically (live read).
///
///         Hardcoded invariants the module CANNOT violate:
///           - operation = Call (no DelegateCall)
///           - value forwarded = 0
///           - target of the Subvault.call is the bound `target` (the protocol contract)
///           - the inner-call shape is fixed by the derived contract (`_buildInnerCall`)
///           - withdrawn underlying is measured by balanceOf(asset, subvault) delta —
///             this guarantees the receiver was the Subvault even if the protocol's
///             own response is unreliable or unstandardized (e.g. Compound V3 Comet
///             which has no return value).
///
///         The module CANNOT supply / approve / borrow / transfer / change Safe owners,
///         threshold, modules, guards, or the fallback handler.
abstract contract BaseWithdrawalModule {
    /// @notice The Safe whose owners may invoke this module.
    address public immutable safe;

    /// @notice The Mellow Subvault that holds the protocol position; receives the funds back.
    address public immutable subvault;

    /// @notice The protocol contract called via Subvault.call (Aave/Sparklend Pool, ERC4626 vault, Comet, etc.).
    address public immutable target;

    /// @notice The underlying asset the Subvault's protocol position is denominated in.
    ///         The Subvault's pre/post `asset` balance delta is the authoritative
    ///         "amount withdrawn" measurement.
    address public immutable asset;

    /// @notice Emitted on every successful withdrawal triggered by this module.
    /// @param caller          The Safe owner that invoked the module.
    /// @param requestedAmount The amount the caller requested to withdraw (may be `type(uint256).max`).
    /// @param withdrawnAmount The actual increase in the Subvault's `asset` balance (ground truth).
    event WithdrawalExecuted(address indexed caller, uint256 requestedAmount, uint256 withdrawnAmount);

    error NotSafeOwner(address caller);
    error ZeroAddress();
    error ZeroAmount();
    error WithdrawalNotAllowedByVerifier();
    error SafeExecutionFailed();

    constructor(address safe_, address subvault_, address target_, address asset_) {
        if (safe_ == address(0) || subvault_ == address(0) || target_ == address(0) || asset_ == address(0)) {
            revert ZeroAddress();
        }
        safe = safe_;
        subvault = subvault_;
        target = target_;
        asset = asset_;
    }

    /// @notice Withdraw `amount` from the bound protocol back to the Subvault.
    /// @dev    Semantics of `amount` are protocol-specific and defined by the derived module.
    ///         For Aave V3 / Sparklend / Compound V3 it is in underlying. For ERC4626
    ///         redeem-style modules it is in shares. In all cases `type(uint256).max`
    ///         means "withdraw everything".
    /// @return withdrawnAmount The increase in the Subvault's `asset` balance (in underlying).
    function withdraw(uint256 amount) external returns (uint256 withdrawnAmount) {
        return _executeWithdrawal(amount);
    }

    /// @notice Convenience: withdraw the full position.
    function withdrawAll() external returns (uint256 withdrawnAmount) {
        return _executeWithdrawal(type(uint256).max);
    }

    function _executeWithdrawal(uint256 amount) internal returns (uint256 withdrawnAmount) {
        if (amount == 0) revert ZeroAmount();
        if (!IOwnerManager(safe).isOwner(msg.sender)) revert NotSafeOwner(msg.sender);

        // 1. Build the inner call — protocol-specific.
        bytes memory innerData = _buildInnerCall(amount);

        // 2. Pre-flight: check the Mellow Verifier already whitelists (safe, target, selector)
        //    under ONCHAIN_COMPACT. Failing here gives a clearer error than reverting deep
        //    inside Subvault.call -> Verifier.verifyCall.
        address verifier = IMellowSubvault(subvault).verifier();
        if (!IMellowVerifier(verifier).isAllowedCall(safe, target, innerData)) {
            revert WithdrawalNotAllowedByVerifier();
        }

        // 3. Empty ONCHAIN_COMPACT payload — the verifier consults its on-chain allowlist.
        IMellowVerifier.VerificationPayload memory payload = IMellowVerifier.VerificationPayload({
            verificationType: IMellowVerifier.VerificationType.ONCHAIN_COMPACT,
            verificationData: "",
            proof: new bytes32[](0)
        });

        // 4. Outer call: Subvault.call(target, 0, innerData, payload).
        bytes memory outerData = abi.encodeCall(IMellowSubvault.call, (target, 0, innerData, payload));

        // 5. Snapshot pre-balance of the Subvault's `asset` balance — ground truth.
        uint256 balanceBefore = IERC20Balance(asset).balanceOf(subvault);

        // 6. Drive the Safe to execute (operation = Call, value = 0).
        (bool success, bytes memory returnData) =
            IModuleManager(safe).execTransactionFromModuleReturnData(subvault, 0, outerData, Enum.Operation.Call);
        if (!success) {
            // Bubble the inner revert reason if any.
            if (returnData.length == 0) {
                revert SafeExecutionFailed();
            }
            // solhint-disable no-inline-assembly
            assembly ("memory-safe") {
                revert(add(returnData, 0x20), mload(returnData))
            }
        }

        // 7. Post-balance: the actual withdrawn amount in underlying.
        uint256 balanceAfter = IERC20Balance(asset).balanceOf(subvault);
        withdrawnAmount = balanceAfter - balanceBefore;

        emit WithdrawalExecuted(msg.sender, amount, withdrawnAmount);
    }

    /// @notice Derived-contract hook: build the inner protocol call data.
    /// @dev    The first 4 bytes of the returned data must be the function selector
    ///         that the Mellow Verifier will recognize under ONCHAIN_COMPACT.
    ///         The selector + receiver are pinned by the derived contract; users cannot
    ///         redirect funds anywhere other than the Subvault.
    function _buildInnerCall(uint256 amount) internal view virtual returns (bytes memory);
}
