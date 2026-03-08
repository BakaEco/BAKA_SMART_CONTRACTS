// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

// OZ Upgradeable
import "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";

// Tokens
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";
import "@openzeppelin/contracts/token/ERC1155/utils/ERC1155Receiver.sol";
import "@openzeppelin/contracts/utils/introspection/ERC165.sol";

/**
 * @dev Minimal burnable interface for ERC1155 items.
 * Your item contract should implement this (common in OZ-derivatives).
 */
interface IERC1155Burnable {
    function burn(address account, uint256 id, uint256 value) external;
}

interface IVoting {

    /// @notice Getter for `Proposal[] public proposals`
    /// Matches the compiler-generated function signature.
    function proposals(uint256 index) external view returns (string memory desc, uint256 start, uint256 end, uint256 phase, bool tallied, bool cancelled, uint256 winning);

    function PHASE2_PERIOD() external view returns (uint256);
    function currentPhase() external view returns (uint256);
}

contract Phase2BattleManager is
    Initializable,
    UUPSUpgradeable,
    OwnableUpgradeable,
    ReentrancyGuardUpgradeable,
    ERC1155Receiver
{
    using SafeERC20 for IERC20;

    /*//////////////////////////////////////////////////////////////
                              CONSTANTS
    //////////////////////////////////////////////////////////////*/

    uint64 public constant INITIAL_TIME = 24 hours; // per player
    uint16 public constant WIN_KEEP_BPS = 9310;     // 93.10%
    uint16 public constant RESERVE_TAKE_BPS = 690;  // 6.90% of winner's stake
    uint16 public constant BPS_DENOM = 10000;

    /*//////////////////////////////////////////////////////////////
                               STRUCTS
    //////////////////////////////////////////////////////////////*/

    enum BattleResult {
        Pending,
        AttackerWin,
        DefenderWin,
        Tie
    }

    struct ClockData {
        uint64 timeLeftAttacker;
        uint64 timeLeftDefender;
        uint64 lastTurnTimestamp;
        bool attackerTurn; // whose clock is currently running
    }

    struct Battle {
        uint256 battleId;
        uint256 phase;
        address attacker;
        address defender;
        uint256[] attackerNFTs;
        uint256[] defenderNFTs;
        address stakeToken; // ERC20
        uint256 attackerStake;
        uint256 defenderStake;
        BattleResult result;
        bool finalized;
        uint64 startTime;
        ClockData clock;
    }

    struct PlayerStats {
        uint32 wins;
        uint32 losses;
        uint32 ties;
        uint32 battles;
    }

    /*//////////////////////////////////////////////////////////////
                             STATE
    //////////////////////////////////////////////////////////////*/

    // External contracts
    address public reserveContract;
    address public itemNFT; // ERC1155 burnable (items)
    // address public bearNFT; // ERC721 Baka Bears
    address public votingContract;

    // Incremental battle id
    uint256 public nextBattleId;

    // battleId => Battle
    mapping(uint256 => Battle) public battles;

    // phase => player => battleIds
    mapping(uint256 => mapping(address => uint256[])) public userBattlesByPhase;

    // phase => tokenId (Bear) => active battleId (0 if unlocked)
    mapping(uint256 => mapping(uint256 => uint256)) public bearLock;

    // phase => tokenId => eliminated?
    mapping(uint256 => mapping(uint256 => bool)) public eliminated;

    // phase => player => stats
    mapping(uint256 => mapping(address => PlayerStats)) public stats;

    mapping(address => bool) public whitelistedTokens;

    /*//////////////////////////////////////////////////////////////
                               EVENTS
    //////////////////////////////////////////////////////////////*/

    event BattleInitiated(
        uint256 indexed phase,
        uint256 indexed battleId,
        address indexed attacker,
        address defender,
        uint256[] attackerNFTs,
        uint256[] defenderNFTs,
        address stakeToken,
        uint256 attackerStake,
        uint64 startTime
    );

    event DefenderJoined(
        uint256 indexed phase,
        uint256 indexed battleId,
        address indexed defender,
        uint256 defenderStake
    );

    event StakeRaised(
        uint256 indexed phase,
        uint256 indexed battleId,
        address indexed by,
        uint256 addAmount,
        uint256 attackerStake,
        uint256 defenderStake
    );

    event ItemUsed(
        uint256 indexed phase,
        uint256 indexed battleId,
        address indexed user,
        uint256 itemId,
        uint256 amount,
        string effect
    );

    event BattleFinalized(
        uint256 indexed phase,
        uint256 indexed battleId,
        BattleResult result,
        uint256 attackerStake,
        uint256 defenderStake,
        uint256 timestamp
    );

    event NftsEliminated(
        uint256 indexed phase,
        uint256 indexed battleId,
        address indexed loser,
        uint256[] tokenIds
    );

    event StatsUpdated(
        uint256 indexed phase,
        address indexed player,
        uint32 wins,
        uint32 losses,
        uint32 ties,
        uint32 battles
    );

    event StakeTokenWhitelisted(address indexed token, bool allowed);
    event SetReserve(address indexed reserve);
    event SetItemNFT(address indexed item);
    // event SetBearNFT(address indexed bear);

    /*//////////////////////////////////////////////////////////////
                            INITIALIZER / UUPS
    //////////////////////////////////////////////////////////////*/

    function initialize(
        address _reserveContract,
        address _itemNFT,
        address _votingContract
        // address _bearNFT
    ) public initializer {
        __Ownable_init(msg.sender);
        __UUPSUpgradeable_init();
        __ReentrancyGuard_init();

        require(_reserveContract != address(0), "reserve=0");
        require(_itemNFT != address(0), "item=0");
        // require(_bearNFT != address(0), "bear=0");

        reserveContract = _reserveContract;
        itemNFT = _itemNFT;
        // bearNFT = _bearNFT;
        votingContract = _votingContract;
        nextBattleId = 1;

        emit SetReserve(_reserveContract);
        emit SetItemNFT(_itemNFT);
        // emit SetBearNFT(_bearNFT);
    }

    function _authorizeUpgrade(address) internal override onlyOwner {}

    /*//////////////////////////////////////////////////////////////
                           ADMIN SETTERS
    //////////////////////////////////////////////////////////////*/

    function setReserve(address _reserve) external onlyOwner {
        require(_reserve != address(0), "reserve=0");
        reserveContract = _reserve;
        emit SetReserve(_reserve);
    }

    function setItemNFT(address _item) external onlyOwner {
        require(_item != address(0), "item=0");
        itemNFT = _item;
        emit SetItemNFT(_item);
    }

    // function setBearNFT(address _bear) external onlyOwner {
    //     require(_bear != address(0), "bear=0");
    //     bearNFT = _bear;
    //     emit SetBearNFT(_bear);
    // }

    /*//////////////////////////////////////////////////////////////
                           INTERNAL HELPERS
    //////////////////////////////////////////////////////////////*/

    // function _checkOwnershipBatch(address owner, uint256[] memory tokenIds) internal view {
    //     IERC721 bear = IERC721(bearNFT);
    //     for (uint256 i = 0; i < tokenIds.length; i++) {
    //         require(bear.ownerOf(tokenIds[i]) == owner, "Bear not owned");
    //     }
    // }

    function _lockBears(uint256 phase, uint256[] memory ids, uint256 battleId) internal {
        for (uint256 i = 0; i < ids.length; i++) {
            require(bearLock[phase][ids[i]] == 0, "Bear in active battle");
            bearLock[phase][ids[i]] = battleId;
        }
    }

    function _unlockBears(uint256 phase, uint256[] memory ids) internal {
        for (uint256 i = 0; i < ids.length; i++) {
            if (bearLock[phase][ids[i]] != 0) {
                bearLock[phase][ids[i]] = 0;
            }
        }
    }

    function _eliminateBears(uint256 phase, uint256[] memory ids) internal {
        for (uint256 i = 0; i < ids.length; i++) {
            eliminated[phase][ids[i]] = true;
        }
    }

    function _tickClock(Battle storage b) internal returns (bool expiredNow) {
        // Deduct elapsed time from the side whose turn is active
        uint64 nowTs = uint64(block.timestamp);
        if (b.clock.lastTurnTimestamp == 0) {
            b.clock.lastTurnTimestamp = nowTs;
            return false;
        }

        uint64 elapsed = nowTs - b.clock.lastTurnTimestamp;
        if (elapsed == 0) return false;

        // if (b.clock.attackerTurn) {
            // running attacker's clock
            if (elapsed >= b.clock.timeLeftAttacker) {
                b.clock.timeLeftAttacker = 0;
                b.clock.lastTurnTimestamp = nowTs;
                return true;
            } else {
                b.clock.timeLeftAttacker -= elapsed;
            }
        // } else {
            // running defender's clock
            if (elapsed >= b.clock.timeLeftDefender) {
                b.clock.timeLeftDefender = 0;
                b.clock.lastTurnTimestamp = nowTs;
                return true;
            } else {
                b.clock.timeLeftDefender -= elapsed;
            }
        // }

        b.clock.lastTurnTimestamp = nowTs;
        return false;
    }

    function _switchTurn(Battle storage b) internal {
        b.clock.attackerTurn = !b.clock.attackerTurn;
        b.clock.lastTurnTimestamp = uint64(block.timestamp);
    }

    function _ensurePhase(uint256 phase, Battle storage b) internal view {
        require(b.phase == phase, "Phase mismatch");
    }

    function _checkActivePhase(uint256 phase) internal view returns (bool) {
        (,,uint256 end,,,,) = IVoting(votingContract).proposals(phase);
        uint256 phase2 = IVoting(votingContract).PHASE2_PERIOD();
        return ((phase2 + end) > block.timestamp);
    }

    /*//////////////////////////////////////////////////////////////
                             CORE LOGIC
    //////////////////////////////////////////////////////////////*/

    /**
     * @notice Initiate a battle in a given phase.
     * Defender's clock starts first (attacker has already "committed" by initiating).
     */
    function initiateBattle(
        uint256 phase,
        address defender,
        uint256[] calldata attackerNFTs,
        uint256[] calldata defenderNFTs,
        address stakeToken,
        uint256 stakeAmount
    ) external nonReentrant returns (uint256 battleId) {
        uint256 phaseMain = phase;
        address defenderMain = defender;

        require(defender != address(0), "defender=0");
        require(stakeToken != address(0) && whitelistedTokens[stakeToken], "token=0");
        require(stakeAmount > 0, "stake=0");
        require(attackerNFTs.length > 0, "no attacker NFTs");
        require(attackerNFTs.length == defenderNFTs.length, "NFT counts mismatch");
        require(_checkActivePhase(phase), "Phase close");

        // Validate ownership and not eliminated
        // _checkOwnershipBatch(msg.sender, attackerNFTs);
        // _checkOwnershipBatch(defender, defenderNFTs);
        for (uint256 i = 0; i < attackerNFTs.length; i++) {
            require(!eliminated[phase][attackerNFTs[i]], "Attacker NFT eliminated");
            require(!eliminated[phase][defenderNFTs[i]], "Defender NFT eliminated");
        }

        // Lock the bears (no other battle can use them in this phase)
        battleId = nextBattleId++;
        _lockBears(phase, attackerNFTs, battleId);
        _lockBears(phase, defenderNFTs, battleId);

        // Pull stake from attacker
        IERC20(stakeToken).safeTransferFrom(msg.sender, address(this), stakeAmount);

        // Create battle
        Battle storage b = battles[battleId];
        b.battleId = battleId;
        b.phase = phase;
        b.attacker = msg.sender;
        b.defender = defender;
        b.attackerNFTs = attackerNFTs;
        b.defenderNFTs = defenderNFTs;
        b.stakeToken = stakeToken;
        b.attackerStake = stakeAmount;
        b.defenderStake = 0;
        b.result = BattleResult.Pending;
        b.finalized = false;
        b.startTime = uint64(block.timestamp);
        b.clock = ClockData({
            timeLeftAttacker: INITIAL_TIME,
            timeLeftDefender: INITIAL_TIME,
            lastTurnTimestamp: uint64(block.timestamp),
            attackerTurn: false // defender's clock starts
        });

        // Index by phase & player
        userBattlesByPhase[phase][msg.sender].push(battleId);
        userBattlesByPhase[phase][defender].push(battleId);

        // Stats: both increment total battles
        stats[phase][msg.sender].battles += 1;
        stats[phase][defender].battles += 1;

        emit BattleInitiated(
            phase,
            battleId,
            msg.sender,
            defender,
            attackerNFTs,
            defenderNFTs,
            stakeToken,
            stakeAmount,
            b.startTime
        );
        emit StatsUpdated(phaseMain, msg.sender, stats[phaseMain][msg.sender].wins, stats[phaseMain][msg.sender].losses, stats[phaseMain][msg.sender].ties, stats[phaseMain][msg.sender].battles);
        emit StatsUpdated(phaseMain, defenderMain,  stats[phaseMain][defenderMain].wins,  stats[phaseMain][defenderMain].losses,  stats[phaseMain][defenderMain].ties,  stats[phaseMain][defenderMain].battles);
    }

    /**
     * @notice Defender joins and can match or exceed the stake.
     * Counts as a "move" → switches turn to attacker if clock not expired.
     */
    function joinBattle(
        uint256 phase,
        uint256 battleId,
        uint256 defenderStakeAmount
    ) external nonReentrant {
        Battle storage b = battles[battleId];
        _ensurePhase(phase, b);
        require(!b.finalized && b.result == BattleResult.Pending, "Battle over");
        require(msg.sender == b.defender, "Only defender");
        require(_checkActivePhase(phase), "Phase close");

        // Tick defender's clock (defender's turn initially)
        bool expired = _tickClock(b);
        require(!expired, "Defender time expired");

        // Transfer stake from defender
        require(defenderStakeAmount > 0, "stake=0");
        IERC20(b.stakeToken).safeTransferFrom(msg.sender, address(this), defenderStakeAmount);
        b.defenderStake += defenderStakeAmount;

        emit DefenderJoined(phase, battleId, msg.sender, defenderStakeAmount);

        // After committing a move, switch turn
        _switchTurn(b);

        emit StakeRaised(phase, battleId, msg.sender, defenderStakeAmount, b.attackerStake, b.defenderStake);
    }

    /**
     * @notice Either side raises (counters) the stake. Counts as a "move".
     */
    function raiseStake(
        uint256 phase,
        uint256 battleId,
        uint256 addAmount
    ) external nonReentrant {
        Battle storage b = battles[battleId];
        _ensurePhase(phase, b);
        require(!b.finalized && b.result == BattleResult.Pending, "Battle over");
        require(addAmount > 0, "add=0");
        require(_checkActivePhase(phase), "Phase close");

        // Tick the *current* player's clock (the actor must be the side whose turn is running)
        bool expired = _tickClock(b);
        require(!expired, "Clock expired");

        if (b.clock.attackerTurn) {
            // It's attacker turn; only attacker may act
            require(msg.sender == b.attacker, "Only attacker turn");
            IERC20(b.stakeToken).safeTransferFrom(msg.sender, address(this), addAmount);
            b.attackerStake += addAmount;
        } else {
            // It's defender turn
            require(msg.sender == b.defender, "Only defender turn");
            IERC20(b.stakeToken).safeTransferFrom(msg.sender, address(this), addAmount);
            b.defenderStake += addAmount;
        }

        emit StakeRaised(phase, battleId, msg.sender, addAmount, b.attackerStake, b.defenderStake);

        // Commit move → switch
        _switchTurn(b);
    }

    /**
     * @notice Use an item and burn it. Counts as a "move" (switches turn).
     * Effect semantics are off-chain; we just emit the event and burn.
     */
    function useItem(
        uint256 phase,
        uint256 battleId,
        uint256 itemId,
        uint256 amount,
        string calldata effect
    ) external nonReentrant {
        Battle storage b = battles[battleId];
        _ensurePhase(phase, b);
        require(!b.finalized && b.result == BattleResult.Pending, "Battle over");
        require(amount > 0, "amount=0");
        require(msg.sender == b.attacker || msg.sender == b.defender, "Not participant");

        bool expired = _tickClock(b);
        require(!expired, "Clock expired");

        // Burn player's item
        IERC1155(itemNFT).safeTransferFrom(
            msg.sender,
            address(this),
            itemId,
            amount,
            ""
        );

        IERC1155Burnable(itemNFT).burn(address(this), itemId, amount);
        
        if (itemId == 1) {
            // Decrease opponent timer by 3h per use, but leave at least 1h
            uint256 minLeft = 1 hours;
            uint256 reduce = 3 hours * amount;

            if (msg.sender == b.attacker) {
                uint256 t = uint256(b.clock.timeLeftDefender);
                if (t > minLeft) {
                    uint256 newT = (t > (minLeft + reduce)) ? (t - reduce) : minLeft;
                    b.clock.timeLeftDefender = uint64(newT);
                    emit ItemUsed(phase, battleId, msg.sender, itemId, amount, effect);
                } else {
                    require(false, "!Not Allow");
                }
            } else {
                uint256 t = uint256(b.clock.timeLeftAttacker);
                if (t > minLeft) {
                    uint256 newT = (t > (minLeft + reduce)) ? (t - reduce) : minLeft;
                    b.clock.timeLeftAttacker = uint64(newT);
                    emit ItemUsed(phase, battleId, msg.sender, itemId, amount, effect);
                } else {
                    require(false, "!Not Allow");
                }
            }

            // Counts as a move
            _switchTurn(b);
            return;
        }

        if (itemId == 0) {
            // Escape card: you leave the fight => you lose, opponent wins
            BattleResult r = (msg.sender == b.attacker)
                ? BattleResult.DefenderWin
                : BattleResult.AttackerWin;

            _settleAndRecord(b, r);

            // Emit same finalize event so backend jobs understand it
            emit BattleFinalized(b.phase, b.battleId, r, b.attackerStake, b.defenderStake, block.timestamp);
            return;
        }
    }

    /**
     * @notice Finalize when someone's 24h clock reaches zero.
     * Anyone can call; payouts per rules; unlocks bears; loser eliminated.
     */
    function finalizeBattle(
        uint256 phase,
        uint256 battleId
    ) external nonReentrant {
        Battle storage b = battles[battleId];
        _ensurePhase(phase, b);
        require(!b.finalized && b.result == BattleResult.Pending, "Already over");

        // Tick current side's clock; ensure expired
        bool expired = _tickClock(b);
        if(_checkActivePhase(phase) == true) {
            require(expired || b.clock.timeLeftAttacker == 0 || b.clock.timeLeftDefender == 0, "No expiry");
        }

        // Determine winner by stake at this instant
        BattleResult result;
        if (b.attackerStake > b.defenderStake) {
            result = BattleResult.AttackerWin;
        } else if (b.defenderStake > b.attackerStake) {
            result = BattleResult.DefenderWin;
        } else {
            result = BattleResult.Tie;
        }

        _settleAndRecord(b, result);

        emit BattleFinalized(phase, battleId, result, b.attackerStake, b.defenderStake, block.timestamp);
    }

    /*//////////////////////////////////////////////////////////////
                          INTERNAL SETTLEMENT
    //////////////////////////////////////////////////////////////*/

    function _settleAndRecord(Battle storage b, BattleResult result) internal {
        b.result = result;
        b.finalized = true;

        IERC20 token = IERC20(b.stakeToken);
        uint256 total = b.attackerStake + b.defenderStake;

        if (result == BattleResult.Tie) {
            // Both forfeit all to reserve; no NFTs eliminated
            token.safeTransfer(reserveContract, total);
            _unlockBears(b.phase, b.attackerNFTs);
            _unlockBears(b.phase, b.defenderNFTs);

            stats[b.phase][b.attacker].ties += 1;
            stats[b.phase][b.defender].ties += 1;

        } else if (result == BattleResult.AttackerWin) {
            // Winner keeps 93.1% of own stake; all else → reserve
            uint256 winnerShare = (b.attackerStake * WIN_KEEP_BPS) / BPS_DENOM; // 93.1% of attacker's own
            uint256 toReserve = total - winnerShare; // defender 100% + 6.9% of attacker

            token.safeTransfer(b.attacker, winnerShare);
            token.safeTransfer(reserveContract, toReserve);

            // Eliminate defender NFTs
            _eliminateBears(b.phase, b.defenderNFTs);
            emit NftsEliminated(b.phase, b.battleId, b.defender, b.defenderNFTs);

            // Unlock winner bears; loser bears remain eliminated (implicitly not re-lockable for phase)
            _unlockBears(b.phase, b.attackerNFTs);
            _unlockBears(b.phase, b.defenderNFTs); // unlock mapping even if eliminated (can't be re-used)

            stats[b.phase][b.attacker].wins += 1;
            stats[b.phase][b.defender].losses += 1;

        } else if (result == BattleResult.DefenderWin) {
            uint256 winnerShare = (b.defenderStake * WIN_KEEP_BPS) / BPS_DENOM; // 93.1% of defender's own
            uint256 toReserve = total - winnerShare;

            token.safeTransfer(b.defender, winnerShare);
            token.safeTransfer(reserveContract, toReserve);

            // Eliminate attacker NFTs
            _eliminateBears(b.phase, b.attackerNFTs);
            emit NftsEliminated(b.phase, b.battleId, b.attacker, b.attackerNFTs);

            _unlockBears(b.phase, b.attackerNFTs);
            _unlockBears(b.phase, b.defenderNFTs);

            stats[b.phase][b.defender].wins += 1;
            stats[b.phase][b.attacker].losses += 1;
        }

        emit StatsUpdated(b.phase, b.attacker, stats[b.phase][b.attacker].wins, stats[b.phase][b.attacker].losses, stats[b.phase][b.attacker].ties, stats[b.phase][b.attacker].battles);
        emit StatsUpdated(b.phase, b.defender, stats[b.phase][b.defender].wins, stats[b.phase][b.defender].losses, stats[b.phase][b.defender].ties, stats[b.phase][b.defender].battles);
    }

    /*//////////////////////////////////////////////////////////////
                             VIEW HELPERS
    //////////////////////////////////////////////////////////////*/

    function getBattle(uint256 battleId) external view returns (Battle memory) {
        return battles[battleId];
    }

    function getUserBattles(uint256 phase, address user) external view returns (uint256[] memory) {
        return userBattlesByPhase[phase][user];
    }

    function getClocks(uint256 battleId) external view returns (uint64, uint64, uint64, bool) {
        Battle storage b = battles[battleId];
        return (b.clock.timeLeftAttacker, b.clock.timeLeftDefender, b.clock.lastTurnTimestamp, b.clock.attackerTurn);
    }

    function isBearLocked(uint256 phase, uint256 tokenId) external view returns (bool, uint256 activeBattleId) {
        activeBattleId = bearLock[phase][tokenId];
        return (activeBattleId != 0, activeBattleId);
    }

    function isBearEliminated(uint256 phase, uint256 tokenId) external view returns (bool) {
        return eliminated[phase][tokenId];
    }

    /**
     * @notice Owner can whitelist or remove a stake token.
     */
    function setStakeTokenWhitelist(address token, bool allowed) external onlyOwner {
        require(token != address(0), "token=0");
        whitelistedTokens[token] = allowed;
        emit StakeTokenWhitelisted(token, allowed);
    }

    /**
     * @notice Returns whether a token is whitelisted for staking.
     */
    function isStakeTokenWhitelisted(address token) external view returns (bool) {
        return whitelistedTokens[token];
    }

    function onERC1155Received(
        address,
        address,
        uint256,
        uint256,
        bytes calldata
    ) external pure override returns (bytes4) {
        return this.onERC1155Received.selector;
    }

    function onERC1155BatchReceived(
        address,
        address,
        uint256[] calldata,
        uint256[] calldata,
        bytes calldata
    ) external pure override returns (bytes4) {
        return this.onERC1155BatchReceived.selector;
    }
}
