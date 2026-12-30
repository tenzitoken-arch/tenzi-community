// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {EIP712Upgradeable} from "@openzeppelin/contracts-upgradeable/utils/cryptography/EIP712Upgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {Ownable2StepUpgradeable} from "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";

/// @dev The two Matrix reads the registry needs (same on TENZI_MatrixCommunity and TENZI_Matrix).
interface ITenziMatrixLinks {
    function linkOrder(address user) external view returns (uint32);
    function defaultReferrer() external view returns (address);
}

/**
 * @title TENZI_GenesisRegistry
 * @notice On-chain Genesis status of TENZI Matrix members (UUPS proxy): a Genesis number from 1 to 5,000,
 *         assigned once per wallet in the order numbers are granted (not the Matrix link order). Status and
 *         number only: no tokens, balances, rewards or claims. No Telegram data is stored on-chain.
 * @dev
 * Grant routes. Both share one number sequence and the 5,000 cap (MAX_GENESIS).
 * - Attested (verifyGenesis): the wallet presents an EIP-712 GenesisAttestation signed by the attestor
 *   key, which the TENZI bot uses after off-chain (Telegram) verification. Anyone may submit it: the
 *   attestation names the wallet, so a relayer cannot redirect it. Each attestation id (attId, an
 *   opaque non-zero random value) can be used once.
 * - Manual (grantGenesis): the owner grants a number without an attestation, with a mandatory reason
 *   emitted in GenesisManuallyGranted. The reason is public and permanent on-chain: it must not contain
 *   personal or confidential information. At most MAX_MANUAL_GRANTS (500), counted inside the 5,000. Because of this route, the 5,000 numbers are not necessarily the first 5,000
 *   Telegram-verified members.
 * Eligibility on both routes: already linked in the Matrix (linkOrder > 0), not the Matrix root, not
 * already Genesis, and fewer than 5,000 numbers granted.
 *
 * Attestation limits
 * - Accepted from issuedAt - MAX_CLOCK_SKEW until deadline, with deadline - issuedAt at most
 *   MAX_ATTESTATION_LIFETIME (1 hour).
 * - At most hourlyLimit attested grants per fixed 1-hour window (block.timestamp / 1 hour). The owner
 *   sets the limit between 1 and MAX_GENESIS; initialize sets DEFAULT_HOURLY_LIMIT. Manual grants are
 *   not counted.
 * - Replay protection: each attId is single-use, and the EIP-712 domain ("TENZI Genesis", "1") binds
 *   signatures to this chain and proxy address.
 *
 * Owner controls (the TENZI Safe Multisig in production)
 * - setAttestor: rotates the attestor key (unused attestations of the previous key stop working at
 *   once), or closes attested issuance with address(0). Signatures are checked against the current
 *   attestor only and do not name the key: if a former key is set again, its unused attestations that
 *   are still inside their time window (at most MAX_ATTESTATION_LIFETIME) become valid again. Used
 *   attestation ids stay used.
 * - pause / unpause: stops or resumes every new grant, on both routes. Granted numbers and reads are
 *   unaffected.
 * - setHourlyLimit, grantGenesis, upgradeToAndCall (UUPS), two-step ownership transfer.
 *
 * Permanence: there is no function to revoke or reassign a granted number. Any future implementation
 * of this proxy must preserve this property.
 *
 * Initial state after initialize: not paused; attested issuance open with the given attestor, or
 * closed if it is address(0); manual route available to the owner. No number can be granted before
 * the wallet is linked in the Matrix.
 */
contract TENZI_GenesisRegistry is
    Initializable,
    UUPSUpgradeable,
    Ownable2StepUpgradeable,
    PausableUpgradeable,
    EIP712Upgradeable
{
    uint32 public constant MAX_GENESIS = 5_000;
    uint32 public constant MAX_MANUAL_GRANTS = 500;

    uint32 public constant DEFAULT_HOURLY_LIMIT = 250;
    uint256 public constant MAX_ATTESTATION_LIFETIME = 1 hours;
    uint256 public constant MAX_CLOCK_SKEW = 5 minutes;
    uint256 private constant WINDOW = 1 hours;

    bytes32 public constant GENESIS_ATTESTATION_TYPEHASH =
        keccak256("GenesisAttestation(address wallet,bytes32 attId,uint256 issuedAt,uint256 deadline)");

    /// @custom:storage-location erc7201:tenzi.storage.GenesisRegistry
    struct GenesisStorage {
        address matrix;                              // Matrix proxy (same address across its upgrades)
        address attestor;                            // 0 = issuance closed
        uint32 count;                                // Genesis numbers granted so far
        mapping(address => uint32) numberOf;         // wallet -> Genesis number (0 = not Genesis)
        mapping(uint32 => address) walletOf;         // Genesis number -> wallet
        mapping(bytes32 => bool) attestationUsed;    // attId -> used
        uint32 manualCount;                          // manual grants so far (max MAX_MANUAL_GRANTS)
        // The next three fields follow manualCount and pack into the same slot.
        uint32 hourlyLimit;                          // attested grants per 1-hour window (0 = DEFAULT_HOURLY_LIMIT)
        uint32 windowId;                             // block.timestamp / 1 hour of the current window
        uint32 windowCount;                          // attested grants in that window
    }

    // keccak256(abi.encode(uint256(keccak256("tenzi.storage.GenesisRegistry")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_LOCATION =
        0xdfdc369f684e44b17c4936c90820799e7b60a68a8be8233b8046f66e58242e00;

    error GenesisZeroAddress();
    error GenesisMatrixNotContract();
    error GenesisClosed();
    error GenesisExpired();
    error GenesisAttestationUsed();
    error GenesisAlready();
    error GenesisFull();
    error GenesisNotLinked();
    error GenesisRootNotEligible();
    error GenesisBadAttestation();
    error GenesisManualLimit();
    error GenesisEmptyReason();
    error GenesisAttestationLifetime();
    error GenesisNotYetValid();
    error GenesisHourlyLimit();
    error GenesisBadLimit();

    event GenesisGranted(address indexed wallet, uint32 indexed genesisNumber, uint32 linkOrder, bytes32 attId);
    /// @dev Emitted with GenesisGranted (attId = 0) for a manual grant; carries the public reason.
    event GenesisManuallyGranted(address indexed wallet, uint32 indexed genesisNumber, string reason);
    event GenesisAttestorChanged(address indexed previousAttestor, address indexed newAttestor);
    event GenesisHourlyLimitChanged(uint32 previousLimit, uint32 newLimit);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes the proxy (not paused).
    /// @param owner_ Owner (the TENZI Safe Multisig in production); ownership moves in two steps.
    /// @param matrix_ The Matrix proxy (must be a contract).
    /// @param attestor_ Attestor key used by the bot; address(0) starts with attested issuance closed.
    function initialize(address owner_, address matrix_, address attestor_) external initializer {
        if (owner_ == address(0) || matrix_ == address(0)) revert GenesisZeroAddress();
        if (matrix_.code.length == 0) revert GenesisMatrixNotContract();
        __UUPSUpgradeable_init();
        __Ownable_init(owner_);
        __Pausable_init();
        __EIP712_init("TENZI Genesis", "1");
        GenesisStorage storage $ = _s();
        $.matrix = matrix_;
        $.attestor = attestor_;
        $.hourlyLimit = DEFAULT_HOURLY_LIMIT;
        emit GenesisAttestorChanged(address(0), attestor_);
        emit GenesisHourlyLimitChanged(0, DEFAULT_HOURLY_LIMIT);
    }

    function version() external pure returns (string memory) {
        return "genesis-2";
    }

    // ===== Grant =====

    /// @notice Grants the next Genesis number to `wallet`. Callable by anyone with a valid attestation.
    /// @param wallet Wallet named in the attestation.
    /// @param attId Single-use attestation id (non-zero).
    /// @param issuedAt Issue time signed by the attestor.
    /// @param deadline Last valid timestamp of the attestation.
    /// @param signature Attestor's EIP-712 signature.
    function verifyGenesis(address wallet, bytes32 attId, uint256 issuedAt, uint256 deadline, bytes calldata signature)
        external
        whenNotPaused
        returns (uint32 genesisNumber)
    {
        GenesisStorage storage $ = _s();
        address attestor_ = $.attestor;
        if (attestor_ == address(0)) revert GenesisClosed();
        if (block.timestamp > deadline) revert GenesisExpired();
        if (deadline <= issuedAt || deadline - issuedAt > MAX_ATTESTATION_LIFETIME) revert GenesisAttestationLifetime();
        if (issuedAt > block.timestamp + MAX_CLOCK_SKEW) revert GenesisNotYetValid();
        if (attId == bytes32(0)) revert GenesisBadAttestation(); // 0 marks manual grants in GenesisGranted
        if ($.attestationUsed[attId]) revert GenesisAttestationUsed();
        uint32 order = _checkEligible($, wallet);

        bytes32 digest = _hashTypedDataV4(keccak256(abi.encode(GENESIS_ATTESTATION_TYPEHASH, wallet, attId, issuedAt, deadline)));
        (address signer, ECDSA.RecoverError err, ) = ECDSA.tryRecover(digest, signature);
        if (err != ECDSA.RecoverError.NoError || signer != attestor_) revert GenesisBadAttestation();

        _countHourly($);
        $.attestationUsed[attId] = true;
        genesisNumber = _assign($, wallet, order, attId);
    }

    /// @notice Owner: grants the next Genesis number without an attestation, with a mandatory public
    ///         reason. At most MAX_MANUAL_GRANTS (500) in total, counted inside the 5,000. Same
    ///         eligibility rules as verifyGenesis.
    /// @param wallet Linked member to grant.
    /// @param reason Public reason, stored permanently in the event log. It must not contain personal or
    ///        confidential information.
    function grantGenesis(address wallet, string calldata reason)
        external
        onlyOwner
        whenNotPaused
        returns (uint32 genesisNumber)
    {
        if (bytes(reason).length == 0) revert GenesisEmptyReason();
        GenesisStorage storage $ = _s();
        if ($.manualCount >= MAX_MANUAL_GRANTS) revert GenesisManualLimit();
        uint32 order = _checkEligible($, wallet);
        $.manualCount += 1;
        genesisNumber = _assign($, wallet, order, bytes32(0));
        emit GenesisManuallyGranted(wallet, genesisNumber, reason);
    }

    /// @dev At most hourlyLimit attested grants per fixed 1-hour window.
    function _countHourly(GenesisStorage storage $) private {
        uint32 w = uint32(block.timestamp / WINDOW);
        uint32 limit = $.hourlyLimit == 0 ? DEFAULT_HOURLY_LIMIT : $.hourlyLimit;
        uint32 n = $.windowId == w ? $.windowCount : 0;
        if (n >= limit) revert GenesisHourlyLimit();
        $.windowId = w;
        $.windowCount = n + 1;
    }

    /// @dev Rules shared by both routes. Returns the wallet's Matrix link order.
    function _checkEligible(GenesisStorage storage $, address wallet) private view returns (uint32 order) {
        if ($.numberOf[wallet] != 0) revert GenesisAlready();
        if ($.count >= MAX_GENESIS) revert GenesisFull();
        ITenziMatrixLinks m = ITenziMatrixLinks($.matrix);
        if (wallet == m.defaultReferrer()) revert GenesisRootNotEligible();
        order = m.linkOrder(wallet);
        if (order == 0) revert GenesisNotLinked();
    }

    function _assign(GenesisStorage storage $, address wallet, uint32 order, bytes32 attId) private returns (uint32 n) {
        n = $.count + 1;
        $.count = n;
        $.numberOf[wallet] = n;
        $.walletOf[n] = wallet;
        emit GenesisGranted(wallet, n, order, attId);
    }

    // ===== Owner =====

    /// @notice Owner: rotates the attestor key, or closes attested issuance with address(0). Unused
    ///         attestations signed by the previous key stop working at once. If a former key is set
    ///         again, its unused attestations still inside their time window are accepted again.
    function setAttestor(address next) external onlyOwner {
        GenesisStorage storage $ = _s();
        emit GenesisAttestorChanged($.attestor, next);
        $.attestor = next;
    }

    /// @notice Owner: attested grants allowed per 1-hour window (1..MAX_GENESIS).
    function setHourlyLimit(uint32 next) external onlyOwner {
        if (next == 0 || next > MAX_GENESIS) revert GenesisBadLimit();
        GenesisStorage storage $ = _s();
        emit GenesisHourlyLimitChanged(hourlyLimit(), next);
        $.hourlyLimit = next;
    }

    /// @notice Owner: stops new grants (both routes). Granted numbers and every read are unaffected.
    function pause() external onlyOwner { _pause(); }
    function unpause() external onlyOwner { _unpause(); }

    function _authorizeUpgrade(address) internal override onlyOwner {}

    // ===== Views =====

    function matrix() external view returns (address) { return _s().matrix; }
    function attestor() external view returns (address) { return _s().attestor; }
    function genesisCount() external view returns (uint32) { return _s().count; }
    function manualGrantCount() external view returns (uint32) { return _s().manualCount; }
    function genesisNumberOf(address wallet) external view returns (uint32) { return _s().numberOf[wallet]; }
    function walletOfGenesis(uint32 genesisNumber) external view returns (address) { return _s().walletOf[genesisNumber]; }
    function isGenesis(address wallet) external view returns (bool) { return _s().numberOf[wallet] != 0; }
    function attestationUsed(bytes32 attId) external view returns (bool) { return _s().attestationUsed[attId]; }
    /// @notice Current hourly limit (a stored 0 reads as DEFAULT_HOURLY_LIMIT).
    function hourlyLimit() public view returns (uint32) { uint32 l = _s().hourlyLimit; return l == 0 ? DEFAULT_HOURLY_LIMIT : l; }
    /// @notice Attested grants still possible in the current 1-hour window.
    function hourlyRemaining() external view returns (uint32) {
        GenesisStorage storage $ = _s();
        uint32 used = $.windowId == uint32(block.timestamp / WINDOW) ? $.windowCount : 0;
        uint32 l = hourlyLimit();
        return used >= l ? 0 : l - used;
    }

    /// @notice EIP-712 digest the attestor signs (helper for the bot and tests).
    function attestationDigest(address wallet, bytes32 attId, uint256 issuedAt, uint256 deadline) external view returns (bytes32) {
        return _hashTypedDataV4(keccak256(abi.encode(GENESIS_ATTESTATION_TYPEHASH, wallet, attId, issuedAt, deadline)));
    }

    function _s() internal pure returns (GenesisStorage storage $) {
        assembly { $.slot := STORAGE_LOCATION }
    }
}
