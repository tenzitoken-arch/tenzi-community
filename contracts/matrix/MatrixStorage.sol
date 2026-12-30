// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/**
 * @title MatrixStorage
 * @notice Storage layout of the TENZI Matrix proxy. Every implementation of the proxy inherits it:
 *         TENZI_MatrixCommunity (the network, no economic functionality) and TENZI_Matrix (the same
 *         network plus the Economy). Because both use this single layout, an upgrade of the proxy
 *         between them keeps every member, sponsor, position and counter, provided the new
 *         implementation follows the layout rules below.
 * @dev    Layout rules (upgrade safety):
 *         - Sequential slots 0..26 are fixed. The order, type and packing of every variable below
 *           must never change, and neither may the field order of `User` and `MatrixStats` or the
 *           numeric values of the enums.
 *         - New sequential variables are appended after slot 26, before `__gap`, and `__gap` shrinks
 *           by the number of slots they take.
 *         - Implementations declare no immutables and no state variables of their own.
 *         - The OpenZeppelin v5 upgradeable parents (Initializable, UUPSUpgradeable,
 *           Ownable2StepUpgradeable, ReentrancyGuardUpgradeable, PausableUpgradeable,
 *           EIP712Upgradeable) keep their state in ERC-7201 namespaces, not in these slots.
 *         - The continuity ring keeps its state in the ERC-7201 namespace
 *           `tenzi.storage.MatrixContinuity` (ContinuityStorage below), outside the sequential slots,
 *           so appended sequential variables can never collide with it.
 *         - MatrixContinuity reads `users` (slot 8), `_children` (slot 12) and `autofillHead`
 *           (slot 13) by slot number.
 *         Variables marked "Economy" are used only by TENZI_Matrix and keep their zero value in
 *         TENZI_MatrixCommunity.
 */
abstract contract MatrixStorage {
    // ===== Types (part of the layout: never reorder fields or enum values) =====
    // ProjectPhase value 0 (ONBOARDING) is the Community phase; TENZI_MatrixCommunity keeps it fixed.
    enum ProjectPhase { ONBOARDING, PRIVATE_SALE, PRELAUNCH, PRESALE, ACTIVE }
    enum MatrixMode   { SOFT, STRICT }

    struct User {
        address parent;         // physical parent (placement); may differ from the sponsor
        bool    hasParent;
        address sponsor;        // sponsor recorded at link time
        bool    hasSponsor;
        // Placement counters of this member as a physical parent: children placed under it, and of
        // them in direct slots and in AUTO slots. Not the number of people it sponsored.
        uint16  childCount;
        uint8   directCount;
        uint8   autoCount;
        bool    isWhitelisted;  // exclusion flag set by the owner (see MatrixCore.setWhitelist)
        uint64  linkedAt;       // timestamp of the link
        uint256 totalEarned;    // Economy; 0 in Community
    }

    // Positions in a member's own matrix, per level and in total; `completed` is set when `total`
    // reaches MAX_MATRIX_POSITIONS (111,110).
    struct MatrixStats {
        uint32 l1;
        uint32 l2;
        uint32 l3;
        uint32 l4;
        uint32 l5;
        uint32 total;
        bool completed;
    }

    // ===== Sequential slots 0..20 =====
    IERC20  public rewardToken;          // 0   Economy
    address public tenziToken;           // 1   Economy (0 in Community: isQualified is always false)
    /// @custom:oz-renamed-from hookToken
    address public rewardsDistributor;   // 2   Economy: rewards distributor contract; 0 in Community
    address public airdropVault;         // 3   Economy
    address public operationsWallet;     // 4:0 Economy
    ProjectPhase public phase;           // 4:20
    MatrixMode   public matrixMode;      // 4:21
    address public defaultReferrer;      // 5   community root
    uint256 public minTenziToQualify;    // 6   Economy
    uint256 public claimThreshold;       // 7   Economy
    mapping(address => User) public users;                 // 8
    mapping(address => MatrixStats) public matrixStats;    // 9
    mapping(address => uint256) public pendingRewards;     // 10  Economy; always 0 in Community
    mapping(address => uint256) public nonces;             // 11  EIP-712 link nonces
    mapping(address => address[]) internal _children;      // 12  children in placement order
    mapping(address => mapping(uint8 => address)) public autofillHead;                          // 13
    mapping(address => mapping(uint8 => address)) public autofillTail;                          // 14
    mapping(address => mapping(uint8 => mapping(address => address))) internal _autofillNext;   // 15
    mapping(address => mapping(uint8 => mapping(address => address))) internal _autofillPrev;   // 16
    mapping(address => mapping(uint8 => mapping(address => bool))) internal _inAutofillQueue;   // 17
    address public onboardingPrizeVault;                   // 18  Economy
    address public promotedCommunityReferrer;              // 19:0
    uint64  public communityPromotionEndsAt;               // 19:20
    mapping(address => bool) public linkedViaCommunity;    // 20

    // ===== Sequential slots 21..23 =====
    address public communityFund;                          // 21  Economy
    // uint256 on purpose: a smaller type would pack into slot 21 with communityFund.
    uint256 public linkCount;                              // 22  members linked so far
    mapping(address => uint32) public linkOrder;           // 23  1-based link order, 0 = not linked

    // ===== Sequential slots 24..25: sponsor invitations =====
    /// @notice sponsor => inviteId => revoked (permanent once set)
    mapping(address => mapping(bytes32 => bool)) public inviteRevoked;   // 24
    /// @notice sponsor => current personal invitation epoch. revokeAllInvites() increments it, which
    ///         invalidates every invitation the sponsor signed with an earlier epoch.
    mapping(address => uint256) public inviteEpoch;                      // 25

    // ===== Sequential slot 26: global invitation round =====
    /// @notice Current global invitation round (0 until the owner starts one). Invitations carry the
    ///         round they were signed in. After the owner starts a new round, invitations of the
    ///         previous round stay valid until inviteGraceEnd; invitations of older rounds are rejected.
    uint64 public globalInviteEpoch;                       // 26:0
    uint64 public inviteGraceEnd;                          // 26:8  end of the previous round's grace (timestamp)

    /// @dev Reserved for future sequential variables (47 slots, from slot 27). Shrink by the number of
    ///      slots appended above.
    uint256[47] private __gap;

    // ===== Continuity ring: ERC-7201 namespace, no sequential slot =====
    // Read and written only by the library MatrixContinuity.
    /// @notice Anchor ring of one ring owner (a branch head whose own matrix has no AUTO room).
    ///         At level L the groups are the members at depth L-1 under the ring owner and the anchors
    ///         are their children (depth L). Groups take turns in a circular list; inside a group, its
    ///         anchors take turns.
    struct ContinuityRing {
        address prev;      // group before the one whose turn it is (circular list); 0 = no group left at this level
        uint8 level;       // current level; 0 = ring not started (uint8: see MatrixContinuity, type limits)
        address nextHead;  // groups of the next level (the anchors of this level), FIFO head
        address nextTail;  // FIFO tail
        address expand;    // group of the current level whose children are being copied to the next level
        address pending;   // retired groups whose children are still being copied (stack)
    }
    /// @custom:storage-location erc7201:tenzi.storage.MatrixContinuity
    struct ContinuityStorage {
        mapping(address => ContinuityRing) rings;
        /// @dev ring owner => node => next node (circular list of groups, next-level FIFO or pending stack)
        mapping(address => mapping(address => address)) next;
        /// @dev ring owner => group => packed word: bits 0-7 index of the anchor whose turn it is,
        ///      bits 8-23 mask of exhausted anchors (bit i = child i has no AUTO room),
        ///      bits 24-31 number of children already copied to the next level
        mapping(address => mapping(address => uint256)) groups;
        /// @dev sponsor => index of the branch (child of the sponsor) whose turn it is, taken modulo
        ///      the number of children. Declared after `groups`, so the fields above keep their positions.
        mapping(address => uint256) branchTurn;
    }
}
