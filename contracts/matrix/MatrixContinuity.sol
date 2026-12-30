// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MatrixStorage} from "./MatrixStorage.sol";

/**
 * @title MatrixContinuity
 * @notice Continuity placement of the TENZI Matrix: where a link goes when the sponsor's own 5-level
 *         matrix has no AUTO room left. The sponsor stays the sponsor; only the physical position
 *         moves deeper into the sponsor's tree.
 * @dev
 * Deployment and storage
 * - Deployed as a separate linked library. MatrixCore calls the external functions `pick`,
 *   `afterLink` and `advance` through DELEGATECALL, so the code runs on the Matrix proxy's storage
 *   and is not part of the Matrix implementation bytecode. The library has no state of its own.
 * - Ring state lives in the ERC-7201 namespace `tenzi.storage.MatrixContinuity`
 *   (MatrixStorage.ContinuityStorage). Member data is read from the fixed sequential slots of
 *   MatrixStorage: `users` (slot 8), `_children` (slot 12) and `autofillHead` (slot 13). These slot
 *   numbers must stay in step with MatrixStorage.
 *
 * Branch rotation (outer turn), `_pickBranch(sponsor, steps)`
 * - The branches of a sponsor are its children in the matrix (direct and automatic), in `_children`
 *   order. branchTurn[sponsor] points to the branch whose turn it is.
 * - Starting at that branch, in turn order, each branch is offered the link:
 *   (a) if the branch head's own matrix has AUTO room, the link is placed there (no ring work);
 *   (b) otherwise the branch head's anchor ring is asked for a place with a budget of `steps` units.
 *   At most two ring attempts are made per link. A branch whose ring is already closed is skipped
 *   without using an attempt; once both attempts are used, the remaining branches are only checked
 *   for room in their own matrix.
 * - The turn pointer moves to the branch after the one that received the link. A branch that could
 *   not take the link keeps no claim on later links; it is offered links again when the rotation
 *   reaches it.
 * - If no branch takes the link, the link reverts:
 *   MatrixRingBusy(ring) if at least one ring attempt ended without a place (budget used up, or the
 *   ring closed during the attempt); `ring` is the first such branch, and
 *   advanceContinuity(ring, steps) moves it forward (or records its closure, after which links skip it);
 *   MatrixFull if every branch has no room and a closed ring.
 * - Every branch keeps its own ring and level: a branch that has to go one level deeper does so in its
 *   own turns, without delaying the others.
 *
 * Anchor ring (inner turn), `_pick(ringOwner, steps)`
 * - Level L of a ring: the groups are the members at depth L-1 under the ring owner and the anchors
 *   are their children (depth L). Level 1 has a single group, the ring owner itself.
 * - Groups take turns in a circular list and, inside a group, anchors take turns. An anchor with AUTO
 *   room in its own matrix receives the link (MatrixCore placement inside the anchor's matrix). An
 *   anchor without room is marked exhausted; a group whose anchors are all exhausted is retired.
 * - The children of each group are copied, in order, to the next level's FIFO. When a level has no
 *   group left, retired groups still pending are copied first and then the next level starts.
 * - A ring is closed when it has started and has no group, nothing pending, no next level and no
 *   expansion group: it has no place to give. Growth through links is not expected to close a ring,
 *   because every exhausted anchor has at least seven children that form the next level; a closed ring
 *   is therefore an anomaly to investigate (see MatrixCore.continuityRing).
 * - Pointer states that contradict each other (no next level but a tail or an expansion group, or a
 *   broken circular list) revert MatrixFull.
 *
 * Bounded work
 * - A unit is a group visit, an anchor check, or one child copied while a level drains. Starting a new
 *   level uses no unit and is always followed by a counted group visit.
 * - `pick`: each ring attempt uses at most `steps` units (MatrixCore passes RING_STEPS), plus one
 *   own-matrix check per branch and a few reads per closed-ring check.
 * - `afterLink`: at most PUSH_CAP units (a child copied, or a move to the next group being expanded).
 * - Gas per link is bounded by these budgets, not by the size of the network. It is not constant.
 *
 * Type limits
 * - ContinuityRing.level and RingPick.depth are uint8 and use checked arithmetic. The depth returned by
 *   `pick` is the anchor's AUTO-slot depth (1 to 5) plus the ring level plus one, so it would exceed 255
 *   from about ring level 250, and the level itself cannot pass 255. Beyond those values the operation
 *   reverts (arithmetic overflow); nothing wraps around. Each ring level requires every anchor of the
 *   previous level to have no AUTO room, which takes a number of members that grows exponentially with
 *   the level, so these limits are not expected to be reached.
 *
 * Progress and reverts
 * - In a link that succeeds, all ring work of its attempts is stored (exhausted anchors, retired
 *   groups, copied children, new levels), including the work of a ring that used up its budget before
 *   the link went to another branch. Ordinary traffic therefore moves rings forward.
 * - In a link that reverts (MatrixRingBusy or MatrixFull), the EVM discards all of that work.
 * - `advance` (MatrixCore.advanceContinuity) does the same ring work with a caller-chosen budget,
 *   stores it and places no one. It does not revert for lack of steps; it reverts MatrixFull on a
 *   closed ring. MatrixCore does not allow it while the Matrix is paused.
 */
library MatrixContinuity {
    uint8 internal constant AUTO_SLOTS = 7; // MAX_CHILD - MAX_DIRECT
    uint8 internal constant MAX_DEPTH = 5;
    uint256 internal constant PUSH_CAP = 2; // afterLink budget, in units

    // keccak256(abi.encode(uint256(keccak256("tenzi.storage.MatrixContinuity")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant STORAGE_SLOT = 0xdae8ddac3cb6d810577dd53c731b361f1372a31b77e83d4cae656fc771caaf00;

    /// @notice A ring started (level 1) or moved to a new level.
    event ContinuityLevel(address indexed owner, uint8 level);
    /// @notice No place can be given: every branch has no room and a closed ring, `advance` was called
    ///         on a closed ring, or the ring pointers contradict each other.
    error MatrixFull();
    /// @notice No branch took the link and `ring` used up its budget (or closed) during its attempt:
    ///         call advanceContinuity(ring, steps), then retry the link.
    error MatrixRingBusy(address ring);

    struct RingPick {
        address group;   // ring group whose turn was used, or the branch head if placed in its own matrix;
                         // 0 = not placed (budget used up, or ring closed)
        address prev;    // predecessor of the group in the circular list
        address anchor;  // child of the group whose matrix received the link
        uint256 idx;     // anchor index in _children[group]
        address parent;  // parent of the new member
        uint8 depth;     // depth of the new member from the ring owner (from the sponsor once returned by pick)
        address ring;    // branch whose anchor ring placed the link (0 = the branch head's own matrix)
    }

    // ----- storage: ring namespace, and MatrixStorage slots 8 (users), 12 (_children), 13 (autofillHead) -----
    function _ring() internal pure returns (MatrixStorage.ContinuityStorage storage $) { assembly { $.slot := STORAGE_SLOT } }
    function _users() private pure returns (mapping(address => MatrixStorage.User) storage m) { assembly { m.slot := 8 } }
    function _children() private pure returns (mapping(address => address[]) storage m) { assembly { m.slot := 12 } }
    function _heads() private pure returns (mapping(address => mapping(uint8 => address)) storage m) { assembly { m.slot := 13 } }

    // ----- linked-library entry points -----
    /// @notice MatrixCore: position for a link whose sponsor `owner_` has no AUTO room in its own matrix.
    ///         Reverts MatrixRingBusy or MatrixFull when no branch takes the link.
    function pick(address owner_, uint256 steps) external returns (RingPick memory) { return _pickBranch(owner_, steps); }
    /// @notice MatrixCore, after the member is stored: updates the ring that placed the link (turns,
    ///         exhausted anchors, copying). Does nothing when the link went to a branch head's own matrix.
    function afterLink(address, RingPick memory pick_) external { if (pick_.ring != address(0)) _afterLink(pick_.ring, pick_); }
    /// @notice MatrixCore.advanceContinuity: moves the anchor ring of `ring_` forward with `steps` units
    ///         and stores the progress. Starts the ring if `ring_`'s own matrix has no AUTO room; does
    ///         nothing if the ring has not started and the matrix still has room. Reverts MatrixFull on a
    ///         closed ring. Never reverts for lack of steps; places no one.
    function advance(address ring_, uint256 steps) external {
        if (_ringClosed(ring_)) revert MatrixFull();
        if (_ring().rings[ring_].level != 0 || !_hasRoom(ring_)) _pick(ring_, steps);
    }

    // ----- logic -----
    /// @dev Same rule as MatrixCore._autoSlotIn: the owner's AUTO slots, then the head of its shallowest
    ///      non-empty autofill queue. Returns (parent, depth from the owner) or (0, 0).
    function _autoSlotIn(address owner_) private view returns (address, uint8) {
        if (_users()[owner_].autoCount < AUTO_SLOTS) return (owner_, 1);
        mapping(uint8 => address) storage h = _heads()[owner_];
        for (uint8 d = 1; d < MAX_DEPTH; d++) {
            address head = h[d];
            if (head != address(0)) return (head, d + 1);
        }
        return (address(0), 0);
    }

    function _hasRoom(address owner_) private view returns (bool) {
        (address p, ) = _autoSlotIn(owner_);
        return p != address(0);
    }

    /// @dev Started, no group left, nothing to copy and no next level: no place to give, now or later.
    ///      Any other pointer left set is a contradiction, not a closed ring: `_pick` reverts MatrixFull.
    function _ringClosed(address owner_) private view returns (bool) {
        MatrixStorage.ContinuityRing storage r = _ring().rings[owner_];
        return r.prev == address(0) && r.level != 0 && r.pending == address(0)
            && r.nextHead == address(0) && r.nextTail == address(0) && r.expand == address(0);
    }

    /// @notice Branch rotation: offers the link to the branches of `owner_` in turn (see the library
    ///         description). A branch that cannot take it passes it to the next one; nothing is owed to it.
    ///         Called only when `owner_` has no AUTO room, so `owner_` has at least seven children.
    function _pickBranch(address owner_, uint256 steps) internal returns (RingPick memory pick_) {
        address[] storage ch = _children()[owner_];
        uint256 n = ch.length;
        mapping(address => uint256) storage bt = _ring().branchTurn;
        uint256 t = bt[owner_] % n;
        uint256 ringTries = 2; // ring attempts allowed in this link
        address busy;          // first ring tried without a place: the one advanceContinuity must move
        for (uint256 k = 0; k < n; k++) {
            uint256 i = (t + k) % n;
            address branch = ch[i];
            (pick_.parent, pick_.depth) = _autoSlotIn(branch);
            if (pick_.parent != address(0)) {
                pick_.group = branch; // placed in the branch head's own matrix (no ring update)
            } else {
                if (ringTries == 0 || _ringClosed(branch)) continue;
                ringTries -= 1;
                pick_ = _pick(branch, steps);
                if (pick_.group == address(0)) { // budget used up, or just closed: try the next branch
                    if (busy == address(0)) busy = branch;
                    continue;
                }
                pick_.ring = branch;
            }
            bt[owner_] = i + 1;
            pick_.depth += 1;
            return pick_;
        }
        if (busy == address(0)) revert MatrixFull(); // every branch closed
        revert MatrixRingBusy(busy);
    }

    /// @notice Anchor ring of `owner_`: finds the anchor whose turn it is, within `steps` units, marking
    ///         exhausted anchors and retiring exhausted groups on the way. When a level has no group left,
    ///         it first finishes copying the retired groups, then starts the next level. Returns group 0
    ///         when the budget runs out or the ring is closed.
    function _pick(address owner_, uint256 steps) internal returns (RingPick memory pick_) {
        MatrixStorage.ContinuityStorage storage $ = _ring();
        MatrixStorage.ContinuityRing storage r = $.rings[owner_];
        mapping(address => address) storage nx = $.next[owner_];
        mapping(address => uint256) storage gi = $.groups[owner_];
        if (r.level == 0) {
            r.level = 1;
            r.prev = owner_;
            r.expand = owner_;
            nx[owner_] = owner_;
            emit ContinuityLevel(owner_, 1);
        }
        while (steps != 0) {
            address prev = r.prev;
            if (prev == address(0)) {
                if (r.pending != address(0)) {
                    steps = _drain(r, nx, gi, steps);
                    continue;
                }
                address head = r.nextHead;
                address tail = r.nextTail;
                if (head == address(0)) {
                    if (tail != address(0) || r.expand != address(0)) revert MatrixFull(); // contradiction
                    return pick_; // closed: no place (group stays 0)
                }
                nx[tail] = head;
                r.prev = tail;
                r.expand = head;
                r.nextHead = address(0);
                r.nextTail = address(0);
                uint8 level = r.level + 1;
                r.level = level;
                emit ContinuityLevel(owner_, level);
                continue;
            }
            address group = nx[prev];
            if (group == address(0)) revert MatrixFull(); // broken list
            uint256 status;
            (status, steps, pick_.anchor, pick_.idx) = _scanGroup(gi, group, steps - 1);
            if (status == 1) {
                (pick_.parent, pick_.depth) = _autoSlotIn(pick_.anchor);
                pick_.depth += r.level;
                pick_.group = group;
                pick_.prev = prev;
                return pick_;
            }
            if (status == 2) return pick_;
            _retireGroup(r, nx, gi, prev, group);
        }
    }

    /// @dev Checks the anchors of `group_` from its turn index, skipping exhausted ones without using
    ///      units. Status: 0 = every anchor exhausted, 1 = anchor with room found, 2 = budget used up.
    ///      Stores newly exhausted anchors in the packed mask.
    function _scanGroup(mapping(address => uint256) storage gi, address group_, uint256 steps)
        private returns (uint256 status, uint256, address anchor, uint256 idx)
    {
        uint256 info = gi[group_];
        address[] storage ch = _children()[group_];
        uint256 n = ch.length;
        uint256 dead = (info >> 8) & 0xffff;
        for (uint256 k = 0; k < n; k++) {
            idx = ((info & 0xff) + k) % n;
            if (dead & (1 << idx) != 0) continue;
            if (steps == 0) { status = 2; break; }
            steps -= 1;
            anchor = ch[idx];
            if (_hasRoom(anchor)) { status = 1; break; }
            dead |= 1 << idx;
        }
        if (dead != (info >> 8) & 0xffff) gi[group_] = (info & ~uint256(0xffff00)) | (dead << 8);
        return (status, steps, anchor, idx);
    }

    /// @notice After a ring link: marks the anchor exhausted if it filled up, retires the group if all
    ///         its anchors are exhausted (otherwise advances its anchor turn and passes the group turn to
    ///         the next group), then uses up to PUSH_CAP units copying children to the next level
    ///         (pending retired groups first, then the group being expanded).
    function _afterLink(address owner_, RingPick memory pick_) internal {
        MatrixStorage.ContinuityStorage storage $ = _ring();
        MatrixStorage.ContinuityRing storage r = $.rings[owner_];
        mapping(address => address) storage nx = $.next[owner_];
        mapping(address => uint256) storage gi = $.groups[owner_];
        uint256 info = gi[pick_.group];
        uint256 n = _children()[pick_.group].length;
        uint256 dead = (info >> 8) & 0xffff;
        if (!_hasRoom(pick_.anchor)) dead |= 1 << pick_.idx;
        if (dead == (1 << n) - 1) {
            _retireGroup(r, nx, gi, pick_.prev, pick_.group);
        } else {
            gi[pick_.group] = (info & ~uint256(0xffffff)) | (dead << 8) | ((pick_.idx + 1) % n);
            r.prev = pick_.group;
        }
        uint256 budget = PUSH_CAP;
        if (r.pending != address(0)) budget = _drain(r, nx, gi, budget);
        address e = r.expand;
        while (budget != 0 && e != address(0)) {
            budget -= 1;
            uint256 ei = gi[e];
            address[] storage ech = _children()[e];
            uint256 done = ei >> 24;
            if (done < ech.length) {
                _pushNextLevel(r, nx, ech[done]);
                gi[e] = ei + (1 << 24);
            } else {
                e = nx[e];
                r.expand = e;
            }
        }
    }

    /// @dev Takes the group out of the circular list. If some of its children are not yet copied, the
    ///      group goes to the `pending` stack (its next pointer is free once it left the list) and is
    ///      copied later; otherwise its entries are deleted.
    function _retireGroup(
        MatrixStorage.ContinuityRing storage r, mapping(address => address) storage nx,
        mapping(address => uint256) storage gi, address prev_, address group_
    ) private {
        address next = nx[group_];
        if (next == group_) {
            r.prev = address(0);
            next = address(0);
        } else {
            nx[prev_] = next;
        }
        if (r.expand == group_) r.expand = next;
        uint256 done = gi[group_] >> 24;
        if (done < _children()[group_].length) {
            nx[group_] = r.pending;
            r.pending = group_;
            gi[group_] = done << 24;
        } else {
            delete nx[group_];
            delete gi[group_];
        }
    }

    /// @dev Copies up to `budget` children of the pending retired groups; returns the budget left.
    function _drain(
        MatrixStorage.ContinuityRing storage r, mapping(address => address) storage nx,
        mapping(address => uint256) storage gi, uint256 budget
    ) private returns (uint256) {
        address g = r.pending;
        while (budget != 0 && g != address(0)) {
            budget -= 1;
            address[] storage ch = _children()[g];
            uint256 done = gi[g] >> 24;
            _pushNextLevel(r, nx, ch[done]);
            done += 1;
            if (done < ch.length) {
                gi[g] = done << 24;
            } else {
                address below = nx[g];
                delete nx[g];
                delete gi[g];
                g = below;
            }
        }
        r.pending = g;
        return budget;
    }

    /// @dev Appends `node_` to the next level's FIFO.
    function _pushNextLevel(MatrixStorage.ContinuityRing storage r, mapping(address => address) storage nx, address node_) private {
        address tail = r.nextTail;
        if (tail == address(0)) r.nextHead = node_;
        else nx[tail] = node_;
        r.nextTail = node_;
    }
}
