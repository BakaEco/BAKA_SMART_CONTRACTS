// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/token/ERC721/IERC721ReceiverUpgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/utils/structs/EnumerableSetUpgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/access/AccessControlUpgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/proxy/utils/Initializable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/proxy/utils/UUPSUpgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/token/ERC721/IERC721Upgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/token/ERC20/IERC20Upgradeable.sol";

interface IWhitelistTokens {
    function rewardWhitelist(address _token) external view returns(bool);
}

interface IVoting {
    function proposals(uint256 index) external view returns (string memory desc, uint256 start, uint256 end, uint256 phase, bool tallied, bool cancelled, uint256 winning);
    function PHASE2_PERIOD() external view returns (uint256);
    function currentPhase() external view returns (uint256);
}

/**
 * @title SoulSociety
 * @dev UUPS upgradeable reward distribution
 */
contract SoulSociety is Initializable, AccessControlUpgradeable, UUPSUpgradeable {
    using EnumerableSetUpgradeable for EnumerableSetUpgradeable.UintSet;

    AccessControlUpgradeable public roles;
    IWhitelistTokens public whitelist;
    address public lockContract;
    address public bakaNFT;
    address public votingContract;
    

    uint256[] public totalStaked;

    mapping(uint256 => mapping(address => uint256)) public phaseRewards;
    mapping(uint256 => mapping(address => mapping(uint256 => bool))) public claimed;
    mapping(address => EnumerableSetUpgradeable.UintSet) private _deposits;

    // Info of each pool.
    struct PhaseInfo {
        IERC20Upgradeable rewardToken;
        uint256 accPerShare; // Accumulated per share, times 1e12. See below.
        uint256 lastTotalReward; // last total rewards 
        uint256 lastRewardBalance; // lastest last rewards tokens that were distributed
        uint256 totalReward; // total rewards tokens distributed till now by admin
    }

    // Info of each user.
    struct UserInfo {
        uint256 amount;     // How many LP tokens the user has provided.
        uint256 rewardDebt;  // Reward debt
    }

    // Info of each pool.
    PhaseInfo[] public phaseInfo;
    // Info of each user that stakes LP tokens.
    mapping (uint256 => mapping (address => UserInfo)) public userInfo;

    event RewardsAdded(uint256 phase, address token, uint256 amount);
    event RewardsClaimed(uint256 phase, address token, uint256 tokenId, uint256 amount);
    event Deposit(uint _phase, address _user, uint256 indexed amount, uint256[] tokenIds);
    event Withdraw(uint _phase, address _user, uint256 indexed amount, uint256[] tokenIds);

    function initialize(address admin, address whitelistAddr, address lockAddr, address _bakaNFT, address _votingContract) public initializer {
        __AccessControl_init();
        __UUPSUpgradeable_init();
        roles = AccessControlUpgradeable(address(this));
        whitelist = IWhitelistTokens(whitelistAddr);
        lockContract = lockAddr;
        bakaNFT = _bakaNFT;
        votingContract = _votingContract;
        _setupRole(DEFAULT_ADMIN_ROLE, admin);
    }

    modifier onlyManager() {
        require(
            roles.hasRole(DEFAULT_ADMIN_ROLE, msg.sender),
            "SoulSociety: caller is not admin"
        );
        _;
    }

    function _checkActivePhase(uint256 phase) internal view returns (bool) {
        (,,uint256 end,,,,) = IVoting(votingContract).proposals(phase);
        uint256 phase2 = IVoting(votingContract).PHASE2_PERIOD();
        return ((phase2 + end) > block.timestamp);
    }

    function addRewards(
        uint256 phase,
        address[] calldata tokens,
        uint256[] calldata amounts
    ) external onlyManager {
        require(tokens.length == amounts.length, "Length mismatch");
        for (uint256 i = 0; i < tokens.length; i++) {
            address tk = tokens[i];
            require(whitelist.rewardWhitelist(tk), "Token not whitelisted");
            phaseRewards[phase][tk] += amounts[i];
            IERC20Upgradeable(tokens[i]).transferFrom(msg.sender, address(this), amounts[i]);
            emit RewardsAdded(phase, tk, amounts[i]);
        }
    }

    // View function to see pending SLP on frontend.
    function pendingReward(uint256 phase, address _user) external view returns (uint256) {
        PhaseInfo storage pool = phaseInfo[phase];
        UserInfo storage user = userInfo[phase][_user];
        uint256 accPerShare = pool.accPerShare;
        uint256 lpSupply = totalStaked[phase];
        if (lpSupply != 0) {
            uint256 rewardBalance = phaseRewards[phase][address(pool.rewardToken)];
            uint256 _totalReward = rewardBalance - pool.lastRewardBalance;
            accPerShare = accPerShare + (_totalReward * 1e30 / lpSupply);
        }
        return user.amount * accPerShare / (1e30) - (user.rewardDebt);
    }

    // Update reward variables of the given pool to be up-to-date.
    function updatePool(uint256 phase, address _user) internal {
        PhaseInfo storage pool = phaseInfo[phase];
        UserInfo storage user = userInfo[phase][_user];

        uint256 rewardBalance = phaseRewards[phase][address(pool.rewardToken)];
        uint256 _totalReward = pool.totalReward + (rewardBalance - (pool.lastRewardBalance));
        pool.lastRewardBalance = rewardBalance;
        pool.totalReward = _totalReward;
        
        uint256 lpSupply = totalStaked[phase];
        if (lpSupply == 0) {
            pool.accPerShare = 0;
            pool.lastTotalReward = 0;
            user.rewardDebt = 0;
            pool.lastRewardBalance = 0;
            pool.totalReward = 0;          
            return;
        }
       
        uint256 reward = _totalReward - (pool.lastTotalReward);
        pool.accPerShare = pool.accPerShare + (reward * (1e30) / (lpSupply));
        pool.lastTotalReward = _totalReward;
    }

    function claim(uint256 phase) public {
        PhaseInfo storage pool = phaseInfo[phase];
        UserInfo storage user = userInfo[phase][msg.sender];
        updatePool(phase, msg.sender);
        
        uint256 Reward = user.amount * (pool.accPerShare) / (1e30) - (user.rewardDebt);
        pool.rewardToken.transfer(msg.sender, Reward);

        phaseRewards[phase][address(pool.rewardToken)] -= Reward;
        pool.lastRewardBalance = phaseRewards[phase][address(pool.rewardToken)];
        user.rewardDebt = user.amount * (pool.accPerShare) / (1e30);
    }

    function deposit(uint256 phase, address _user, uint256[] memory _tokenIds) public {
        require(_checkActivePhase(phase), "Phase close");
        _checkPhase(phase);
        PhaseInfo storage pool = phaseInfo[phase];
        UserInfo storage user = userInfo[phase][_user];
        updatePool(phase, _user);
        if (user.amount > 0) {
            uint256 Reward = user.amount * (pool.accPerShare) / (1e30) - (user.rewardDebt);
            pool.rewardToken.transfer(_user, Reward);
            phaseRewards[phase][address(pool.rewardToken)] -= Reward;
            pool.lastRewardBalance = phaseRewards[phase][address(pool.rewardToken)];
        }

        for (uint256 i; i < _tokenIds.length; i++) {
            IERC721Upgradeable(bakaNFT).safeTransferFrom(
                msg.sender,
                address(this),
                _tokenIds[i]
            );
            _deposits[_user].add(_tokenIds[i]);
        }
        totalStaked[phase] += _tokenIds.length;
        user.amount += _tokenIds.length;
        user.rewardDebt = user.amount * (pool.accPerShare) / (1e30);

        emit Deposit(phase, _user, _tokenIds.length, _tokenIds);
    }

    function withdraw(uint256 phase, address _user, uint256[] calldata tokenIds) external {
        if(msg.sender != lockContract && !hasRole(DEFAULT_ADMIN_ROLE, msg.sender)) {
            _user = msg.sender;
        }
        PhaseInfo storage pool = phaseInfo[phase];
        UserInfo storage user = userInfo[phase][_user];
        updatePool(phase, _user);
        if(_user != lockContract) {
            require(user.amount > 0, "No stake found");
        }
        
        if (user.amount > 0) {
            uint256 Reward = user.amount * (pool.accPerShare) / (1e30) - (user.rewardDebt);
            pool.rewardToken.transfer(_user, Reward);
            phaseRewards[phase][address(pool.rewardToken)] -= Reward;
            pool.lastRewardBalance = phaseRewards[phase][address(pool.rewardToken)];
        }

        for (uint256 i; i < tokenIds.length; i++) {
            require(
                _deposits[_user].contains(tokenIds[i]),
                "withdraw: Token not deposited"
            );

            _deposits[_user].remove(tokenIds[i]);

            IERC721Upgradeable(bakaNFT).safeTransferFrom(
                address(this),
                _user,
                tokenIds[i],
                ""
            );
        }
        user.amount -= tokenIds.length;
        totalStaked[phase] -= tokenIds.length;
        user.rewardDebt = user.amount * (pool.accPerShare) / (1e30);
        emit Withdraw(phase, _user, tokenIds.length, tokenIds);
    }


    function depositsOf(address account)
        external
        view
        returns (uint256[] memory)
    {
        EnumerableSetUpgradeable.UintSet storage depositSet = _deposits[
            account
        ];
        uint256[] memory tokenIds = new uint256[](depositSet.length());

        for (uint256 i; i < depositSet.length(); i++) {
            tokenIds[i] = depositSet.at(i);
        }

        return tokenIds;
    }

    /**
     * @dev Function to receive the ERC721 tokens.
     */
    function onERC721Received(
        address,
        address,
        uint256,
        bytes calldata
    ) external pure returns (bytes4) {
        return IERC721ReceiverUpgradeable.onERC721Received.selector;
    }

    function _authorizeUpgrade(address) internal override onlyRole(DEFAULT_ADMIN_ROLE) {}

    function _checkPhase(uint256 phase) internal {
        if(phaseInfo.length < phase+1) {
            uint256 len = phase - phaseInfo.length;
            for(uint i=0; i<=len; i++) {
                totalStaked.push(0);
                phaseInfo.push(PhaseInfo({
                    rewardToken : IERC20Upgradeable(honeyToken),
                    accPerShare : 0,
                    lastTotalReward : 0,
                    lastRewardBalance : 0,
                    totalReward : 0
                }));
            }
        }
    }

    address public honeyToken;
    function setHoneyToken(address _token) public onlyManager {
        honeyToken = _token;
    }

    function setWhitelistContractAddress(address _address) public onlyManager {
        whitelist = IWhitelistTokens(_address);
    }
}