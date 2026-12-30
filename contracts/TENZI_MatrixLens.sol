// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

/// @dev Same fields and order as MatrixStorage.User; the public `users` getter returns these static
///      fields as one tuple, so it decodes into this struct.
struct MatrixUserView {
    address parent;
    bool hasParent;
    address sponsor;
    bool hasSponsor;
    uint16 childCount;
    uint8 directCount;
    uint8 autoCount;
    bool isWhitelisted;
    uint64 linkedAt;
    uint256 totalEarned;
}

/// @dev Same fields and order as MatrixStorage.MatrixStats.
struct MatrixStatsView {
    uint32 l1;
    uint32 l2;
    uint32 l3;
    uint32 l4;
    uint32 l5;
    uint32 total;
    bool completed;
}

/// @dev Same ABI tuple as MatrixCore.Invite: the dApp passes the same object to both.
struct InviteView {
    bytes32 id;
    uint256 expiresAt;
    uint256 globalEpoch;
    bytes signature;
}

/// @dev Public getters of the Matrix proxy that the Lens composes (Community and Economy implementations).
interface ITenziMatrixReads {
    function users(address u) external view returns (MatrixUserView memory);
    function matrixStats(address u) external view returns (MatrixStatsView memory);
    function rewardsDistributor() external view returns (address);
    function pendingRewards(address u) external view returns (uint256); // used only if rewardsDistributor() is absent
    function defaultReferrer() external view returns (address);
    function matrixMode() external view returns (uint8);
    function isQualified(address u) external view returns (bool);
    function inviteEpoch(address sponsor) external view returns (uint256);
    function globalInviteEpoch() external view returns (uint64);
    function inviteGraceEnd() external view returns (uint64);
    function inviteRevoked(address sponsor, bytes32 inviteId) external view returns (bool);
    function autofillHead(address owner_, uint8 depth) external view returns (address);
    function eip712Domain() external view returns (
        bytes1 fields, string memory name, string memory version, uint256 chainId,
        address verifyingContract, bytes32 salt, uint256[] memory extensions
    );
    function MATRIX_L0_POOL_BPS() external view returns (uint16);
    function MATRIX_L1_POOL_BPS() external view returns (uint16);
    function MATRIX_L2_POOL_BPS() external view returns (uint16);
    function MATRIX_L3_POOL_BPS() external view returns (uint16);
    function MATRIX_L4_POOL_BPS() external view returns (uint16);
    function MATRIX_L5_POOL_BPS() external view returns (uint16);
}

/// @dev Reads of the rewards distributor contract the Matrix points to (Economy).
interface ITenziRewardsReads {
    function pendingRewards(address u) external view returns (uint256);
    function totalEarned(address u) external view returns (uint256);
}

/// @title TENZI_MatrixLens
/// @notice Read-only views over the TENZI Matrix proxy, kept outside the Matrix implementations so they
///         take no implementation bytecode space.
/// @dev Not upgradeable and not a proxy. No owner, roles, admin functions, custody, transfers or rescue
///      functions, and no storage other than the immutable `matrix` address: the permanent Matrix proxy,
///      fixed at deployment. It never writes state or sends value, calls only view functions, and cannot
///      modify the Matrix.
///      Compatible with any implementation behind the proxy that keeps the read interfaces used here
///      (ITenziMatrixReads, and ITenziRewardsReads for the rewards contract); today TENZI_MatrixCommunity
///      and TENZI_Matrix. If a future implementation changes them, a new, independent Lens is deployed;
///      the Matrix is not affected.
///      Known limitation: getUserRewards returns (0, 0) when rewards are really zero, when the Economy is
///      not active, and when the rewards contract cannot be read. A later Lens version may tell these
///      cases apart.
/// @dev This contract is intended exclusively for read-only
///      operations. It does not provide asset custody,
///      transfer or recovery functions.
///      Assets sent to this address may be permanently lost.
contract TENZI_MatrixLens {
    ITenziMatrixReads public immutable matrix;

    uint8 private constant MODE_STRICT = 1;
    uint8 private constant AUTO_SLOTS = 7; // MAX_CHILD - MAX_DIRECT
    uint8 private constant MAX_DEPTH = 5;
    bytes32 private constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant INVITE_TYPEHASH =
        keccak256("Invite(address sponsor,bytes32 inviteId,uint256 expiresAt,uint256 epoch,uint256 globalEpoch)");

    constructor(address matrix_) {
        require(matrix_.code.length > 0, "matrix not a contract");
        matrix = ITenziMatrixReads(matrix_);
    }

    /// @notice Static fields of a member, without the Economy field totalEarned.
    function getUserCore(address u) external view returns (
        address parent, bool hasParent,
        address sponsor, bool hasSponsor,
        bool isWhitelisted,
        uint16 childCount, uint8 directCount, uint8 autoCount,
        uint64 linkedAt
    ) {
        MatrixUserView memory s = matrix.users(u);
        return (s.parent, s.hasParent, s.sponsor, s.hasSponsor, s.isWhitelisted,
            s.childCount, s.directCount, s.autoCount, s.linkedAt);
    }

    /// @notice Rewards of a member. If the Matrix exposes rewardsDistributor(): read from that contract,
    ///         and (0, 0) when it is unset (Community), has no code, or a read fails. If the Matrix does not
    ///         expose rewardsDistributor(): read from the Matrix's own getters. A result of (0, 0) does not
    ///         tell these cases apart.
    function getUserRewards(address u) external view returns (uint256 totalEarn, uint256 pending) {
        try matrix.rewardsDistributor() returns (address d) {
            if (d == address(0) || d.code.length == 0) return (0, 0);
            try ITenziRewardsReads(d).totalEarned(u) returns (uint256 t) { totalEarn = t; } catch { return (0, 0); }
            try ITenziRewardsReads(d).pendingRewards(u) returns (uint256 p) { pending = p; } catch { return (0, 0); }
        } catch {
            totalEarn = matrix.users(u).totalEarned;
            pending = matrix.pendingRewards(u);
        }
    }

    function matrixProgress(address owner_) external view returns (
        uint32 l1, uint32 l2, uint32 l3, uint32 l4, uint32 l5, uint32 total, bool completed
    ) {
        MatrixStatsView memory s = matrix.matrixStats(owner_);
        return (s.l1, s.l2, s.l3, s.l4, s.l5, s.total, s.completed);
    }

    function isMatrixComplete(address owner_) external view returns (bool) {
        return matrix.matrixStats(owner_).completed;
    }

    function hasReferrer(address u) external view returns (bool) {
        return matrix.users(u).hasParent;
    }

    /// @notice Whether `u` may use the dApp: the root, or a linked member (in STRICT mode, also
    ///         qualified). Not a permission to claim.
    function canInteract(address u) external view returns (bool) {
        if (u == matrix.defaultReferrer()) return true;
        if (!matrix.users(u).hasParent) return false;
        return matrix.matrixMode() != MODE_STRICT || matrix.isQualified(u);
    }

    /// @notice Pool split in basis points, as [L0, L1, L2, L3, L4, L5].
    function getRewardSplitBps() external view returns (uint16[6] memory) {
        return [
            matrix.MATRIX_L0_POOL_BPS(), matrix.MATRIX_L1_POOL_BPS(), matrix.MATRIX_L2_POOL_BPS(),
            matrix.MATRIX_L3_POOL_BPS(), matrix.MATRIX_L4_POOL_BPS(), matrix.MATRIX_L5_POOL_BPS()
        ];
    }

    // ===== Invitation and capacity pre-checks =====

    /// @notice EIP-712 digest a sponsor signs for an invitation, with the sponsor's current epoch and
    ///         the given global round (sign new invites with matrix.globalInviteEpoch()).
    ///         Rebuilt from the Matrix's own EIP-5267 domain, so it always matches what the proxy checks.
    function inviteDigest(address sponsor, bytes32 inviteId, uint256 expiresAt, uint256 globalEpoch) public view returns (bytes32) {
        bytes32 structHash = keccak256(abi.encode(
            INVITE_TYPEHASH, sponsor, inviteId, expiresAt, matrix.inviteEpoch(sponsor), globalEpoch
        ));
        return MessageHashUtils.toTypedDataHash(_matrixDomainSeparator(), structHash);
    }

    function _matrixDomainSeparator() private view returns (bytes32) {
        (, string memory name, string memory version, uint256 chainId, address verifying, , ) = matrix.eip712Domain();
        return keccak256(abi.encode(
            DOMAIN_TYPEHASH, keccak256(bytes(name)), keccak256(bytes(version)), chainId, verifying
        ));
    }

    /// @notice Whether the invitation itself is valid right now: expiry, global round, revocation and
    ///         signature (the same checks as MatrixCore._checkInvite). It does not guarantee that a link
    ///         with it succeeds: the link can still revert for other reasons, such as a paused Matrix, a
    ///         sponsor that is not linked or carries the exclusion flag, a caller already linked or the
    ///         root, or placement. The Matrix stays the authority; this is a pre-check.
    function isInviteValid(address sponsor, InviteView calldata invite) external view returns (bool) {
        if (block.timestamp > invite.expiresAt || matrix.inviteRevoked(sponsor, invite.id)) return false;
        if (!isInviteRoundOpen(invite.globalEpoch)) return false;
        (address signer, ECDSA.RecoverError err, ) =
            ECDSA.tryRecover(inviteDigest(sponsor, invite.id, invite.expiresAt, invite.globalEpoch), invite.signature);
        return err == ECDSA.RecoverError.NoError && signer == sponsor;
    }

    /// @notice Whether invites signed in global round `globalEpoch` are accepted right now: the
    ///         current round always; the previous one until inviteGraceEnd; older ones never.
    function isInviteRoundOpen(uint256 globalEpoch) public view returns (bool) {
        uint256 g = matrix.globalInviteEpoch();
        if (globalEpoch == g) return true;
        return g != 0 && globalEpoch == g - 1 && block.timestamp <= matrix.inviteGraceEnd();
    }

    /// @notice Whether a wallet can receive community links in its own matrix (free AUTO slot or a
    ///         non-empty autofill queue). Same rule the Matrix applies to a promotion winner.
    function hasCommunityCapacity(address owner_) external view returns (bool) {
        if (matrix.users(owner_).autoCount < AUTO_SLOTS) return true;
        for (uint8 d = 1; d < MAX_DEPTH; d++) {
            if (matrix.autofillHead(owner_, d) != address(0)) return true;
        }
        return false;
    }
}
