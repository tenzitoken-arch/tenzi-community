// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {EIP712Upgradeable} from "@openzeppelin/contracts-upgradeable/utils/cryptography/EIP712Upgradeable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MatrixStorage} from "./MatrixStorage.sol";
import {MatrixContinuity} from "./MatrixContinuity.sol";

/**
 * @title MatrixCore
 * @notice Membership and placement engine of the TENZI Matrix, shared by TENZI_MatrixCommunity and
 *         TENZI_Matrix. Both implementations run this code for sponsorship, invitations, placement,
 *         autofill queues, the continuity ring and the community promotion, so their placement rules
 *         are the same. Any future implementation has to be reviewed on its own merits; this
 *         documentation describes the current code only.
 *
 *         Design principle: Community builds the network. Economic activity generates the rewards.
 *         Recruitment itself NEVER generates rewards.
 * @dev
 * Matrix model
 * - Every member has one physical parent and up to MAX_CHILD (10) children: MAX_DIRECT (3) direct
 *   slots, used only by personal links, and 7 automatic (AUTO) slots.
 * - Every member also has its own matrix: the positions up to MAX_DEPTH (5) levels below it, at most
 *   10 + 100 + 1,000 + 10,000 + 100,000 = 111,110 descendant positions (MAX_MATRIX_POSITIONS).
 *   Matrices overlap: a new member takes one position in the matrix of each of its physical ancestors
 *   up to five levels above, and a link updates those (at most five) ancestors only. 111,110 bounds one
 *   member's matrix; it is not a limit on the size of the network.
 * - Sponsor and parent are different relations. The sponsor (who invited the member, or the community
 *   sponsor) is recorded at link time and is not changed by this code. The parent is the physical
 *   position, which can be deep in the sponsor's tree.
 * - The sponsorship relation is independent of economic eligibility. Being recorded as a sponsor does
 *   not make an account eligible for any reward; eligibility is defined by the Economy implementation,
 *   and no rewards exist in Community.
 *
 * Placement of a link (`_findPlacement`), inside the sponsor's own matrix first:
 *   1. personal link only: a free direct slot of the sponsor (its first three personal links);
 *   2. a free AUTO slot of the sponsor;
 *   3. the head of the sponsor's shallowest non-empty autofill queue (depths 1 to 4). Each member has
 *      one FIFO queue per depth of the members below it that still have AUTO room, so earlier-placed
 *      members receive automatic children first;
 *   4. when the sponsor's matrix has no AUTO room left: MatrixContinuity places the link in one of the
 *      sponsor's branches (branch rotation and anchor rings, bounded work per link).
 *   Community links skip step 1 and use AUTO slots only.
 *
 * Invitations (EIP-712, domain "TENZI Matrix", version "1")
 * - A personal link requires an invitation signed off-chain by the sponsor:
 *   Invite(address sponsor,bytes32 inviteId,uint256 expiresAt,uint256 epoch,uint256 globalEpoch).
 *   `epoch` is not sent with the invitation: the contract uses the sponsor's stored inviteEpoch, so
 *   incrementing it invalidates every earlier invitation of that sponsor.
 * - An invitation is reusable: any number of people can link with it until it expires (`expiresAt`), is
 *   revoked individually (revokeInvite), the sponsor increments its epoch (revokeAllInvites), or its
 *   global round closes.
 * - Global rounds: the owner can start a new round (startGlobalInviteEpoch). Invitations of the current
 *   round are accepted; of the previous round, until inviteGraceEnd; of older rounds, never.
 * - On-chain rules and operating policy: the contract enforces `expiresAt` and the grace end exactly as
 *   signed and set. It fixes no invitation lifetime and no grace length; those durations are TENZI
 *   operating policy, applied through the values the sponsor's client signs and the owner sets.
 * - The invitation id is chosen by the client. The contract accepts any id, including 0, but
 *   MemberLinked reports 0 for links without an invitation, so clients use random non-zero ids.
 * - Links can be relayed with the member's EIP-712 signature (linkReferrerBySig,
 *   linkCommunityReferrerBySig), protected by a per-member nonce and a deadline.
 *
 * Community links and root
 * - Without an invitation, a member links under the community sponsor: the root (defaultReferrer) or,
 *   during a 24-hour promotion, the promoted member.
 * - The root is set at initialization, is always accepted as a sponsor, can never link and has no parent.
 *
 * Hooks
 * - `_beforePlacement` and `_afterLink` are empty here and in TENZI_MatrixCommunity. TENZI_Matrix
 *   overrides them (sponsor qualification in STRICT mode; Economy bookkeeping after a link).
 *
 * Pause
 * - While paused, every link function and advanceContinuity revert. Owner functions, views and
 *   invitation revocation (revokeInvite, revokeAllInvites) remain available.
 */
abstract contract MatrixCore is
    MatrixStorage,
    Initializable,
    UUPSUpgradeable,
    Ownable2StepUpgradeable,
    ReentrancyGuardUpgradeable,
    PausableUpgradeable,
    EIP712Upgradeable
{
    // ===== Errors =====
    error MatrixZeroAddress();
    error MatrixBadSponsor();
    error MatrixRootCannotLink();
    error MatrixAlreadyLinked();
    error MatrixSponsorNotLinked();
    /// @notice The sponsor carries the exclusion flag (setWhitelist).
    error MatrixSponsorNotAllowed();
    /// @notice Declared for ABI compatibility; not raised by this code.
    error MatrixSponsorMatrixComplete();
    error MatrixSignatureExpired();
    error MatrixBadSignature();
    error MatrixCommunitySponsorUnset();
    /// @notice The community sponsor in a relayed community link is not the current one.
    error MatrixCommunitySponsorChanged();
    error MatrixInvalidPromoWallet();
    error MatrixPromotionActive();
    error MatrixWinnerNotLinked();
    error MatrixWinnerNotAllowed();
    error MatrixWinnerMatrixComplete();
    error MatrixWinnerNoCapacity();
    /// @notice Raised by MatrixContinuity: no place can be given (see MatrixContinuity.MatrixFull).
    error MatrixFull();
    /// @notice Defensive: an ancestor's matrix is already complete. Placement only uses free slots.
    error MatrixAncestorCompleted();
    error MatrixQueueDepthInvalid();
    /// @notice Defensive: an ancestor's matrix would exceed MAX_MATRIX_POSITIONS.
    error MatrixPositionOverflow();
    /// @notice The invitation expired, or its global round is closed.
    error MatrixInviteExpired();
    error MatrixInviteRevoked();
    /// @notice The invitation signature does not recover to the sponsor (wrong data or old epoch).
    error MatrixBadInvite();
    error MatrixBadGraceEnd();
    /// @notice Raised by MatrixContinuity: the ring of `ring` used up its budget; call
    ///         advanceContinuity(ring, steps), then retry the link.
    error MatrixRingBusy(address ring);

    // ===== Constants =====
    uint16 public constant DENOM_BPS = 10_000;
    uint8  public constant MAX_CHILD  = 10;
    uint8  public constant MAX_DIRECT = 3;
    uint8  public constant MAX_DEPTH  = 5;
    // Economy pool split by level, in basis points (sum 10,000). Read by TENZI_MatrixLens; used only by
    // TENZI_Matrix. No effect in Community.
    uint16 public constant MATRIX_L0_POOL_BPS = 2_000;
    uint16 public constant MATRIX_L1_POOL_BPS = 1_000;
    uint16 public constant MATRIX_L2_POOL_BPS = 1_500;
    uint16 public constant MATRIX_L3_POOL_BPS = 1_500;
    uint16 public constant MATRIX_L4_POOL_BPS = 2_000;
    uint16 public constant MATRIX_L5_POOL_BPS = 2_000;
    // Positions per level of one member's matrix, and their total.
    uint32 public constant CAP_L1 = 10;
    uint32 public constant CAP_L2 = 100;
    uint32 public constant CAP_L3 = 1_000;
    uint32 public constant CAP_L4 = 10_000;
    uint32 public constant CAP_L5 = 100_000;
    uint32 public constant MAX_MATRIX_POSITIONS = 111_110;
    /// @dev Budget of one ring attempt during a link, in MatrixContinuity units (group visit, anchor
    ///      check, child copied). advanceContinuity takes a caller-chosen budget.
    uint256 internal constant RING_STEPS = 6;

    /// @notice MemberLinked.linkType
    uint8 public constant LINK_DIRECT = 0;            // personal invitation, sponsor's direct slot
    uint8 public constant LINK_PERSONAL_AUTOFILL = 1; // personal invitation, placed in an AUTO slot
    uint8 public constant LINK_COMMUNITY = 2;         // community link (AUTO slots only)

    // EIP-712, domain "TENZI Matrix" / "1"
    bytes32 internal constant LINK_TYPEHASH =
        keccak256("Link(address user,address sponsor,uint256 nonce,uint256 deadline)");
    bytes32 internal constant COMMUNITY_LINK_TYPEHASH =
        keccak256("LinkCommunity(address user,address sponsor,uint256 nonce,uint256 deadline)");
    bytes32 internal constant INVITE_TYPEHASH =
        keccak256("Invite(address sponsor,bytes32 inviteId,uint256 expiresAt,uint256 epoch,uint256 globalEpoch)");

    /// @notice A sponsor's signed invitation, reusable until it expires, is revoked or its round closes.
    struct Invite {
        bytes32 id;
        uint256 expiresAt;   // timestamp; accepted while block.timestamp <= expiresAt
        uint256 globalEpoch; // global round the invitation was signed in
        bytes signature; // 65-byte EIP-712 signature by the sponsor
    }

    // ===== Events =====
    event DefaultReferrerChanged(address indexed referrer);
    /// @notice Referral attribution. A member's sponsor may differ from its physical parent.
    event SponsorLinked(address indexed user, address indexed sponsor);
    /// @notice Physical placement: `direct` for a direct slot; depth counted from the sponsor.
    event ParentAssigned(address indexed user, address indexed parent, bool direct, uint8 depthFromSponsor);
    event CommunitySponsorLinked(address indexed user, address indexed sponsor);
    /// @notice Append-only link order (1-based), link type and the invitation used (0 if none).
    event MemberLinked(
        address indexed user, address indexed sponsor, address indexed parent,
        uint32 order, uint8 linkType, bytes32 inviteId
    );
    event WhitelistSet(address indexed user, bool value);
    event MatrixCompleted(address indexed owner);
    event CommunityPromotionStarted(address indexed winner, uint64 endsAt);
    event CommunityPromotionCancelled(address indexed previousWinner);
    event InviteRevoked(address indexed sponsor, bytes32 indexed inviteId);
    event AllInvitesRevoked(address indexed sponsor, uint256 newEpoch);
    event GlobalInviteEpochStarted(uint64 indexed globalEpoch, uint64 graceEnd);

    /// @dev UUPS: only the owner can upgrade the implementation.
    function _authorizeUpgrade(address) internal override onlyOwner {}

    // ===== Owner =====
    /// @notice Owner: stops every link function and advanceContinuity.
    function pause() external onlyOwner { _pause(); }
    /// @notice Owner: resumes linking.
    function unpause() external onlyOwner { _unpause(); }

    /// @notice Owner: sets or clears the exclusion flag of `u` (stored as `isWhitelisted`; the name is
    ///         kept for storage and ABI compatibility). While the flag is set:
    ///         - `u` cannot be the sponsor of new links (MatrixSponsorNotAllowed), so its invitations
    ///           stop working;
    ///         - `u` cannot be made community promotion winner (MatrixWinnerNotAllowed);
    ///         - isQualified(u) returns false.
    ///         The flag does not remove `u` and does not change its sponsor, parent, position or the
    ///         members already linked; it does not stop `u` from linking itself, and `u` can still
    ///         receive automatic placements as a physical parent. It has no effect on the root, which
    ///         is always accepted as a sponsor. Setting it on the active promotion winner makes
    ///         community links revert until the promotion is cancelled or ends.
    /// @param u Account to flag or unflag.
    /// @param v True sets the flag, false clears it.
    function setWhitelist(address u, bool v) external onlyOwner {
        users[u].isWhitelisted = v;
        emit WhitelistSet(u, v);
    }

    // ===== Views =====
    /// @notice Economy qualification: false while no token is configured, so always false in
    ///         TENZI_MatrixCommunity. Otherwise: linked, not the root, not flagged, and holding at least
    ///         minTenziToQualify of the token.
    function isQualified(address u) public view returns (bool) {
        if (tenziToken == address(0)) return false;
        User storage s = users[u];
        if (s.isWhitelisted || u == defaultReferrer || !s.hasParent) return false;
        return IERC20(tenziToken).balanceOf(u) >= minTenziToQualify;
    }

    /// @notice Whether `u` is the root or a linked member.
    function isLinkedActive(address u) public view returns (bool) {
        if (u == defaultReferrer && u != address(0)) return true;
        User storage s = users[u];
        return s.hasParent && s.hasSponsor;
    }

    function sponsorOf(address u) external view returns (address sponsor, bool hasSponsor) {
        User storage s = users[u];
        return (s.sponsor, s.hasSponsor);
    }

    /// @notice Children of `parent_` in placement order.
    function getChildren(address parent_) external view returns (address[] memory) {
        return _children[parent_];
    }

    function getAutofillNext(address owner_, uint8 depth_, address candidate_) external view returns (address) {
        return _autofillNext[owner_][depth_][candidate_];
    }

    function isInAutofillQueue(address owner_, uint8 depth_, address candidate_) external view returns (bool) {
        return _inAutofillQueue[owner_][depth_][candidate_];
    }

    /// @dev Whether a wallet can receive community links in its own matrix (free AUTO slot or a
    ///      non-empty queue). Public read: TENZI_MatrixLens.hasCommunityCapacity.
    function _hasCommunityCapacity(address owner_) internal view returns (bool) {
        (address p, ) = _autoSlotIn(owner_);
        return p != address(0);
    }

    /// @dev First AUTO slot in the owner's own matrix: the owner's AUTO slots, then the head of
    ///      its shallowest non-empty queue. Returns the parent and the new member's depth from
    ///      the owner, or (0, 0) when the owner's matrix has no AUTO room.
    function _autoSlotIn(address owner_) internal view returns (address, uint8) {
        if (users[owner_].autoCount < (MAX_CHILD - MAX_DIRECT)) return (owner_, 1);
        for (uint8 d = 1; d < MAX_DEPTH; d++) {
            address head = autofillHead[owner_][d];
            if (head != address(0)) return (head, d + 1);
        }
        return (address(0), 0);
    }

    // ===== Invitations =====
    /// @notice Revokes one of the caller's invitation ids, for every epoch and round. Permanent.
    function revokeInvite(bytes32 inviteId) external {
        inviteRevoked[msg.sender][inviteId] = true;
        emit InviteRevoked(msg.sender, inviteId);
    }

    /// @notice Revokes every invitation the caller signed so far by incrementing its personal epoch;
    ///         new invitations must be signed with the new epoch.
    function revokeAllInvites() external {
        uint256 next = inviteEpoch[msg.sender] + 1;
        inviteEpoch[msg.sender] = next;
        emit AllInvitesRevoked(msg.sender, next);
    }

    /// @notice Owner: starts a new global invitation round. Invitations of the round that ends stay
    ///         valid until `graceEnd`, then revert MatrixInviteExpired; invitations of any earlier round
    ///         are rejected at once (so a new round started during a grace period also ends that grace).
    ///         The grace length is chosen by the owner for each round as operating policy; the contract
    ///         only requires `graceEnd` to be in the future.
    /// @param graceEnd Timestamp until which invitations of the previous round are accepted.
    function startGlobalInviteEpoch(uint64 graceEnd) external onlyOwner {
        if (graceEnd <= block.timestamp) revert MatrixBadGraceEnd();
        uint64 next = globalInviteEpoch + 1;
        globalInviteEpoch = next;
        inviteGraceEnd = graceEnd;
        emit GlobalInviteEpochStarted(next, graceEnd);
    }

    /// @dev Checks, in order: expiry, global round, individual revocation, and the EIP-712 signature
    ///      by the sponsor over the sponsor's current personal epoch.
    function _checkInvite(address sponsor, Invite calldata invite) internal view {
        if (block.timestamp > invite.expiresAt) revert MatrixInviteExpired();
        uint64 g = globalInviteEpoch;
        if (invite.globalEpoch != g) {
            // only the previous round, and only during its grace period
            if (g == 0 || invite.globalEpoch != g - 1 || block.timestamp > inviteGraceEnd) revert MatrixInviteExpired();
        }
        if (inviteRevoked[sponsor][invite.id]) revert MatrixInviteRevoked();
        bytes32 digest = _hashTypedDataV4(keccak256(abi.encode(
            INVITE_TYPEHASH, sponsor, invite.id, invite.expiresAt, inviteEpoch[sponsor], invite.globalEpoch
        )));
        (address signer, ECDSA.RecoverError err, ) = ECDSA.tryRecover(digest, invite.signature);
        if (err != ECDSA.RecoverError.NoError || signer != sponsor) revert MatrixBadInvite();
    }

    // ===== Linking =====
    /// @notice Personal link: links the caller under `sponsor_` with the sponsor's invitation.
    function linkReferrer(address sponsor_, Invite calldata invite) external whenNotPaused nonReentrant {
        if (sponsor_ == address(0)) revert MatrixBadSponsor();
        _checkInvite(sponsor_, invite);
        _linkReferrer(msg.sender, sponsor_, false, invite.id);
    }

    /// @notice Relayed personal link. `user` signs
    ///         Link(address user,address sponsor,uint256 nonce,uint256 deadline) with its current nonce;
    ///         the sponsor's invitation is checked as in linkReferrer.
    function linkReferrerBySig(
        address user, address sponsor, uint256 deadline, uint8 v, bytes32 r, bytes32 s, Invite calldata invite
    ) external whenNotPaused nonReentrant {
        if (block.timestamp > deadline) revert MatrixSignatureExpired();
        uint256 nonce = nonces[user];
        bytes32 digest = _hashTypedDataV4(keccak256(abi.encode(LINK_TYPEHASH, user, sponsor, nonce, deadline)));
        if (ECDSA.recover(digest, v, r, s) != user) revert MatrixBadSignature();
        _checkInvite(sponsor, invite);
        nonces[user] = nonce + 1;
        _linkReferrer(user, sponsor, false, invite.id);
    }

    /// @notice Community link: links the caller, without an invitation, under the current community
    ///         sponsor (AUTO slots only).
    function linkCommunityReferrer() external whenNotPaused nonReentrant {
        address sponsor = communityReferrer();
        if (sponsor == address(0)) revert MatrixCommunitySponsorUnset();
        _linkReferrer(msg.sender, sponsor, true, bytes32(0));
    }

    /// @notice Relayed community link. `user` signs
    ///         LinkCommunity(address user,address sponsor,uint256 nonce,uint256 deadline); `sponsor` must
    ///         still be the current community sponsor.
    function linkCommunityReferrerBySig(address user, address sponsor, uint256 deadline, uint8 v, bytes32 r, bytes32 sigS)
        external whenNotPaused nonReentrant
    {
        if (block.timestamp > deadline) revert MatrixSignatureExpired();
        if (sponsor == address(0) || sponsor != communityReferrer()) revert MatrixCommunitySponsorChanged();
        uint256 nonce = nonces[user];
        bytes32 digest = _hashTypedDataV4(keccak256(abi.encode(COMMUNITY_LINK_TYPEHASH, user, sponsor, nonce, deadline)));
        if (ECDSA.recover(digest, v, r, sigS) != user) revert MatrixBadSignature();
        nonces[user] = nonce + 1;
        _linkReferrer(user, sponsor, true, bytes32(0));
    }

    /// @dev Hook before placement, for a sponsor other than the root. Empty here; TENZI_Matrix checks
    ///      sponsor qualification in STRICT mode.
    function _beforePlacement(address sponsor_, bool communityOrigin_) internal view virtual {}

    /// @dev Hook after a completed link. Empty here; TENZI_Matrix uses it for Economy bookkeeping.
    function _afterLink(address user_, address sponsor_) internal virtual {}

    /// @dev Common link path: records the sponsor; validates it (the root is always accepted; anyone
    ///      else must be linked, not flagged, and pass `_beforePlacement`); finds the position; updates
    ///      the parent's counters, the autofill queues, the ancestors' matrices and the continuity ring;
    ///      assigns the link order; then calls `_afterLink`.
    function _linkReferrer(address user_, address sponsor_, bool communityOrigin_, bytes32 inviteId_) internal {
        if (sponsor_ == address(0) || sponsor_ == user_) revert MatrixBadSponsor();
        if (user_ == defaultReferrer) revert MatrixRootCannotLink();
        User storage me = users[user_];
        if (me.hasSponsor) revert MatrixAlreadyLinked();

        me.sponsor = sponsor_;
        me.hasSponsor = true;
        emit SponsorLinked(user_, sponsor_);

        // The community root is always a valid sponsor; anyone else must be in the matrix.
        if (!(defaultReferrer != address(0) && sponsor_ == defaultReferrer)) {
            if (!users[sponsor_].hasParent) revert MatrixSponsorNotLinked();
            if (users[sponsor_].isWhitelisted) revert MatrixSponsorNotAllowed();
            _beforePlacement(sponsor_, communityOrigin_);
        }

        // When the sponsor's matrix has no AUTO room, MatrixContinuity places the link deeper in the
        // sponsor's tree; the recorded sponsor does not change. The new position is always a free slot,
        // so none of its ancestors can be complete.
        (address parent_, uint8 depthFromSponsor, bool isDirect, MatrixContinuity.RingPick memory pick) =
            _findPlacement(sponsor_, communityOrigin_);

        me.parent = parent_;
        me.hasParent = true;
        me.linkedAt = uint64(block.timestamp);

        User storage p = users[parent_];
        p.childCount += 1;
        if (isDirect) {
            p.directCount += 1;
        } else {
            p.autoCount += 1;
            if (p.autoCount == (MAX_CHILD - MAX_DIRECT)) _removeFromAncestorAutofillQueues(parent_);
        }

        _children[parent_].push(user_);
        _registerInAncestorMatrices(user_, parent_);
        if (pick.group != address(0)) MatrixContinuity.afterLink(sponsor_, pick);
        emit ParentAssigned(user_, parent_, isDirect, depthFromSponsor);

        if (communityOrigin_) {
            linkedViaCommunity[user_] = true;
            emit CommunitySponsorLinked(user_, sponsor_);
        }

        // Append-only link order (1-based). uint32 holds 4,294,967,295 links; the cast would truncate
        // beyond that, a bound far above any expected network size.
        uint256 next = linkCount + 1;
        linkCount = next;
        uint32 order = uint32(next);
        linkOrder[user_] = order;
        emit MemberLinked(
            user_, sponsor_, parent_, order,
            communityOrigin_ ? LINK_COMMUNITY : (isDirect ? LINK_DIRECT : LINK_PERSONAL_AUTOFILL),
            inviteId_
        );

        _afterLink(user_, sponsor_);
    }

    /// @dev Position inside the sponsor's own matrix: its direct slots (personal links only), its AUTO
    ///      slots, then the head of its shallowest non-empty queue. When that matrix has no AUTO room:
    ///      MatrixContinuity.pick (branch rotation, RING_STEPS per ring attempt).
    function _findPlacement(address sponsor_, bool communityOrigin_)
        internal returns (address parent_, uint8 depth_, bool isDirect_, MatrixContinuity.RingPick memory pick_)
    {
        if (!communityOrigin_ && users[sponsor_].directCount < MAX_DIRECT) return (sponsor_, 1, true, pick_);
        (parent_, depth_) = _autoSlotIn(sponsor_);
        if (parent_ == address(0)) {
            pick_ = MatrixContinuity.pick(sponsor_, RING_STEPS);
            (parent_, depth_) = (pick_.parent, pick_.depth);
        }
    }

    /// @notice Anyone: advances the continuity ring of `owner_` with a budget of `steps` units (marks
    ///         exhausted anchors, retires groups, copies children, starts the next level) and stores the
    ///         progress. Places no one and does not revert for lack of steps. Starts the ring if
    ///         `owner_`'s own matrix has no AUTO room; does nothing if the ring has not started and the
    ///         matrix still has room. Reverts MatrixFull on a closed ring. The ring to advance is the one
    ///         named by MatrixRingBusy. Not available while the contract is paused.
    function advanceContinuity(address owner_, uint256 steps) external whenNotPaused nonReentrant {
        MatrixContinuity.advance(owner_, steps);
    }

    /// @notice State of the continuity ring of `owner_` (level 0 = not started).
    function continuityRing(address owner_) external view returns (ContinuityRing memory) {
        return MatrixContinuity._ring().rings[owner_];
    }

    /// @dev Adds the new member to the matrix counters of up to MAX_DEPTH physical ancestors, enqueues
    ///      it in their autofill queues (depths 1 to 4) and marks a matrix completed when it reaches
    ///      MAX_MATRIX_POSITIONS. The completed and overflow reverts are defensive.
    function _registerInAncestorMatrices(address user_, address parent_) internal {
        address ancestor = parent_;
        for (uint8 level = 1; level <= MAX_DEPTH && ancestor != address(0); level++) {
            MatrixStats storage s = matrixStats[ancestor];
            if (s.completed) revert MatrixAncestorCompleted();
            if      (level == 1) s.l1 += 1;
            else if (level == 2) s.l2 += 1;
            else if (level == 3) s.l3 += 1;
            else if (level == 4) s.l4 += 1;
            else                 s.l5 += 1;
            s.total += 1;
            if (s.total > MAX_MATRIX_POSITIONS) revert MatrixPositionOverflow();
            if (level <= 4) _enqueueAutofillCandidate(ancestor, level, user_);
            if (s.total == MAX_MATRIX_POSITIONS) {
                s.completed = true;
                emit MatrixCompleted(ancestor);
            }
            if (!users[ancestor].hasParent) break;
            ancestor = users[ancestor].parent;
        }
    }

    /// @dev Appends `candidate_` to the owner's queue at `depth_` if it is not queued and has AUTO room.
    function _enqueueAutofillCandidate(address owner_, uint8 depth_, address candidate_) internal {
        if (depth_ < 1 || depth_ >= MAX_DEPTH) revert MatrixQueueDepthInvalid();
        if (_inAutofillQueue[owner_][depth_][candidate_]) return;
        if (users[candidate_].autoCount >= (MAX_CHILD - MAX_DIRECT)) return;
        address tail = autofillTail[owner_][depth_];
        if (tail == address(0)) {
            autofillHead[owner_][depth_] = candidate_;
            autofillTail[owner_][depth_] = candidate_;
        } else {
            _autofillNext[owner_][depth_][tail] = candidate_;
            _autofillPrev[owner_][depth_][candidate_] = tail;
            autofillTail[owner_][depth_] = candidate_;
        }
        _inAutofillQueue[owner_][depth_][candidate_] = true;
    }

    /// @dev Unlinks `candidate_` from the owner's doubly linked queue at `depth_`.
    function _removeAutofillCandidate(address owner_, uint8 depth_, address candidate_) internal {
        if (!_inAutofillQueue[owner_][depth_][candidate_]) return;
        address prev = _autofillPrev[owner_][depth_][candidate_];
        address next = _autofillNext[owner_][depth_][candidate_];
        if (prev == address(0)) autofillHead[owner_][depth_] = next;
        else _autofillNext[owner_][depth_][prev] = next;
        if (next == address(0)) autofillTail[owner_][depth_] = prev;
        else _autofillPrev[owner_][depth_][next] = prev;
        delete _autofillPrev[owner_][depth_][candidate_];
        delete _autofillNext[owner_][depth_][candidate_];
        _inAutofillQueue[owner_][depth_][candidate_] = false;
    }

    /// @dev Called when `node_` has no AUTO slot left: removes it from the queues of its ancestors.
    function _removeFromAncestorAutofillQueues(address node_) internal {
        address ancestor = users[node_].hasParent ? users[node_].parent : address(0);
        for (uint8 depth = 1; depth < MAX_DEPTH && ancestor != address(0); depth++) {
            _removeAutofillCandidate(ancestor, depth, node_);
            if (!users[ancestor].hasParent) break;
            ancestor = users[ancestor].parent;
        }
    }

    // ===== Community promotion (24 h) =====
    /// @notice Effective community sponsor: the promoted member during an active promotion, otherwise
    ///         the root. The root itself never changes.
    function communityReferrer() public view returns (address) {
        if (promotedCommunityReferrer != address(0) && block.timestamp < communityPromotionEndsAt) {
            return promotedCommunityReferrer;
        }
        return defaultReferrer;
    }

    function isCommunityPromotionActive() public view returns (bool) {
        return promotedCommunityReferrer != address(0) && block.timestamp < communityPromotionEndsAt;
    }

    /// @notice Owner: makes `winner` the community sponsor of new community links for 24 hours. The
    ///         winner must be a linked member, not the root, not flagged, with an incomplete matrix and
    ///         AUTO room in its own matrix. One promotion at a time. Members linked during the promotion
    ///         keep the winner as their sponsor.
    function setCommunityPromotion(address winner) external onlyOwner {
        if (winner == address(0) || winner == defaultReferrer) revert MatrixInvalidPromoWallet();
        if (isCommunityPromotionActive()) revert MatrixPromotionActive();
        User storage u = users[winner];
        if (!(u.hasParent && u.hasSponsor)) revert MatrixWinnerNotLinked();
        if (u.isWhitelisted) revert MatrixWinnerNotAllowed();
        if (matrixStats[winner].completed) revert MatrixWinnerMatrixComplete();
        if (!_hasCommunityCapacity(winner)) revert MatrixWinnerNoCapacity();
        promotedCommunityReferrer = winner;
        communityPromotionEndsAt = uint64(block.timestamp + 1 days);
        emit CommunityPromotionStarted(winner, communityPromotionEndsAt);
    }

    /// @notice Owner: ends the promotion at once; members already linked stay linked.
    function cancelCommunityPromotion() external onlyOwner {
        address previous = promotedCommunityReferrer;
        promotedCommunityReferrer = address(0);
        communityPromotionEndsAt = 0;
        emit CommunityPromotionCancelled(previous);
    }
}
