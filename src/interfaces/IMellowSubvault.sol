// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

/// @notice Minimal slice of the Mellow Verifier interface our module needs to construct payloads.
interface IMellowVerifier {
    enum VerificationType {
        ONCHAIN_COMPACT,
        MERKLE_COMPACT,
        MERKLE_EXTENDED,
        CUSTOM_VERIFIER
    }

    struct VerificationPayload {
        VerificationType verificationType;
        bytes verificationData;
        bytes32[] proof;
    }

    struct CompactCall {
        address who;
        address where;
        bytes4 selector;
    }

    function CALLER_ROLE() external view returns (bytes32);
    function ALLOW_CALL_ROLE() external view returns (bytes32);

    function vault() external view returns (address);
    function isAllowedCall(address who, address where, bytes calldata callData) external view returns (bool);

    function allowCalls(CompactCall[] calldata calls) external;
}

/// @notice Minimal slice of the Mellow Subvault `CallModule` surface used by the curator.
interface IMellowSubvault {
    function call(
        address where,
        uint256 value,
        bytes calldata data,
        IMellowVerifier.VerificationPayload calldata payload
    ) external returns (bytes memory response);

    function vault() external view returns (address);
    function verifier() external view returns (address);
}
