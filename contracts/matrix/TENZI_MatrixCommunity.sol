// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MatrixCore} from "./MatrixCore.sol";

/**
 * @title TENZI_MatrixCommunity
 * @notice Community implementation of the TENZI Matrix proxy (UUPS): the persistent on-chain
 *         infrastructure of the TENZI network. It records members, sponsorship, physical placement,
 *         the 5-level matrices, the continuity ring, and personal and community invitations. The logic
 *         is in MatrixCore and the linked library MatrixContinuity, shared with TENZI_Matrix.
 *
 *         Community builds the network. Economic activity generates the rewards. Recruitment itself
 *         NEVER generates rewards.
 * @dev
 * - No economic functionality is active: no token, rewards, claims, vaults or distributions. The
 *   implementation has no custody and no function that holds, transfers or accounts for funds; the
 *   Economy variables of MatrixStorage keep their zero values. The phase is ONBOARDING and the mode
 *   SOFT, both fixed.
 * - The Economy is planned as an upgrade of this same proxy to TENZI_Matrix, calling
 *   initializeEconomy() (reinitializer(2)). Members, sponsors, positions, counters and invitation state
 *   are kept as long as the new implementation preserves the MatrixStorage layout; any upgrade is
 *   reviewed before it is authorised.
 * - Owner: the TENZI Safe Multisig in production. Ownership moves in two steps (Ownable2Step). Owner
 *   functions: upgradeToAndCall (UUPS), pause, unpause, setWhitelist, startGlobalInviteEpoch,
 *   setCommunityPromotion, cancelCommunityPromotion, and the inherited transferOwnership and
 *   renounceOwnership. Renouncing ownership would permanently remove upgrades and pausing.
 * - The proxy is initialized paused: nobody can link until the owner calls unpause().
 */
contract TENZI_MatrixCommunity is MatrixCore {
    error MatrixOwnerIsRoot();

    event CommunityInitialized(address indexed owner, address indexed communityRoot);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes the proxy, paused.
    /// @param owner_ Owner of the proxy (the TENZI Safe Multisig in production), set explicitly and never
    ///        the deployer by default; ownership moves in two steps.
    /// @param communityRoot_ Dedicated community root wallet, distinct from the owner: always accepted as
    ///        a sponsor, can never link.
    function initialize(address owner_, address communityRoot_) external initializer {
        if (owner_ == address(0) || communityRoot_ == address(0)) revert MatrixZeroAddress();
        if (owner_ == communityRoot_) revert MatrixOwnerIsRoot();
        __UUPSUpgradeable_init();
        __Ownable_init(owner_);
        __ReentrancyGuard_init();
        __Pausable_init();
        __EIP712_init("TENZI Matrix", "1");
        phase = ProjectPhase.ONBOARDING;
        matrixMode = MatrixMode.SOFT;
        defaultReferrer = communityRoot_;
        emit DefaultReferrerChanged(communityRoot_);
        emit CommunityInitialized(owner_, communityRoot_);
        // Born paused: linking opens only when the owner calls unpause(). Uses the inherited Pausable
        // state; no extra storage or role.
        _pause();
    }

    /// @notice Implementation identifier.
    function version() external pure returns (string memory) {
        return "community-3";
    }
}
