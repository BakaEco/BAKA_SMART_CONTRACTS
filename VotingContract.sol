// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/access/AccessControlUpgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/proxy/utils/Initializable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/proxy/utils/UUPSUpgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/token/ERC721/IERC721Upgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/token/ERC20/IERC20Upgradeable.sol";
import "./BakaBearsLock.sol";

/**
 * @title VotingContract
 * @dev UUPS upgradeable voting with bribed votes
 */
contract VotingContract is Initializable, AccessControlUpgradeable, UUPSUpgradeable {
    AccessControlUpgradeable public roles;
    BakaBearsLock public lockContract;
    address public briberyContract;
    uint256 public currentPhase;
    IERC721Upgradeable public nft;

    struct Proposal {
        string desc;
        uint256 start;
        uint256 end;
        uint256 phase;
        bool tallied;
        bool cancelled;
        uint256 winning;
    }

    Proposal[] public proposals;
    mapping(uint256 => mapping(uint256 => uint256)) public votes;
    mapping(uint256 => mapping(uint256 => bool)) public hasVotedToken;

    // bribing state
    mapping(uint256 => mapping(address => bool)) public hasBribed;
    mapping(uint256 => address[]) public bribedUsers;

    mapping(uint256 => mapping(uint256 => uint256)) public votedOnByTokenId;
    mapping(uint256 => mapping(address => uint256[])) public userVotesByPhase;
    mapping(uint256 => mapping(address => mapping(uint256 => bool))) public isUserVotesByTokenId;
    mapping(uint256 => mapping(uint256 => bool)) public userBribesAccepted;
    mapping(uint256 => mapping(uint256 => bool)) public userBribesAcceptedForDirectional;
    mapping(uint256 => mapping(address => uint256[])) public userDirectionalBribes;
    mapping(uint256 => mapping(address => uint256[])) public userCurreptedBribes;
    mapping(uint256 => mapping(address => mapping(uint256 => bool))) public userCurreptedBribesTokenAllow;

    event ProposalCreated(uint256 id, uint256 phase);
    event ProposalCancelled(uint256 id);
    event ProposalTallied(uint256 id, uint256 winning);
    event VotesBribed(uint256 proposalId, uint256 choiceId, uint256 count);
    event VoteCast(uint256 proposalId, uint256 choiceId, address voter, uint256 tokenId);
    event BribeVote(uint256 proposalId, uint256 choiceId, address voter, uint256 tokenId);

    function initialize(address rolesAddress, address lockAddress, address nftAddress) public initializer {
        __AccessControl_init();
        __UUPSUpgradeable_init();
        roles = AccessControlUpgradeable(rolesAddress);
        lockContract = BakaBearsLock(lockAddress);
        currentPhase = 1;
        nft = IERC721Upgradeable(nftAddress);
        nft.setApprovalForAll(lockAddress, true);
    }

    modifier onlyAdmin() {
        require(
            roles.hasRole(roles.DEFAULT_ADMIN_ROLE(), msg.sender),
            "VotingContract: caller is not admin"
        );
        _;
    }

    function setNFTAddress(address _nftAddress) external onlyAdmin {
        nft = IERC721Upgradeable(_nftAddress);
        nft.setApprovalForAll(address(lockContract), true);
    }

    function setBriberyContract(address _bribe) external onlyAdmin {
        briberyContract = _bribe;
    }

    function createProposal(string calldata desc, uint256 duration) external onlyAdmin {
        require(nft.balanceOf(soulSociety) == 0 && nft.balanceOf(address(lockContract)) == 0, "Last phase nfts not unstake");
        PHASE2_PERIOD = PHASE2_PERIOD_OLD;
        if (proposals.length > 0) {
            Proposal storage prev = proposals[proposals.length - 1];
            require(prev.tallied || prev.cancelled, "Previous proposal active");
            require((prev.end + PHASE2_PERIOD) < block.timestamp, "Phase2 active");
            currentPhase++;
        }
        proposals.push(
            Proposal(desc, block.timestamp, block.timestamp + duration, currentPhase, false, false, 0)
        );
        emit ProposalCreated(proposals.length - 1, currentPhase);
    }

    function cancelProposal(uint256 pid) external onlyAdmin {
        Proposal storage p = proposals[pid];
        require(!p.tallied && !p.cancelled && block.timestamp >= p.start && block.timestamp <= p.end, "Cannot cancel");
        p.cancelled = true;
        emit ProposalCancelled(pid);
    }

    function vote(uint256 pid, uint256 choiceId, uint256 tokenId) external {
        Proposal storage p = proposals[pid];
        require(!p.cancelled && !p.tallied && block.timestamp >= p.start && block.timestamp <= p.end, "Closed");
        require(!hasVotedToken[pid][tokenId], "NFT used");

        hasVotedToken[pid][tokenId] = true;
        votes[pid][choiceId]++;
        votedOnByTokenId[pid][tokenId] = choiceId;
        userVotesByPhase[pid][msg.sender].push(tokenId);
        isUserVotesByTokenId[pid][msg.sender][tokenId] = true;

        if(nft.ownerOf(tokenId) == msg.sender) {
            uint[] memory tokenIds = new uint256[](1);
            tokenIds[0] = tokenId;
            lockContract.lockNFTs(tokenIds, msg.sender);
        } else if(userBribesAcceptedForDirectional[pid][tokenId] && userCurreptedBribesTokenAllow[pid][msg.sender][tokenId]) {
            userBribesAcceptedForDirectional[pid][tokenId] = false;
        } else {
            require(false, "Not Allowed");
        }
       
        emit VoteCast(pid, choiceId, msg.sender, tokenId);
    }

    function batchVote(uint256 pid, uint256 choiceId, uint256[] memory tokenId) external {
        Proposal storage p = proposals[pid];
        require(!p.cancelled && !p.tallied && block.timestamp >= p.start && block.timestamp <= p.end, "Closed");
        for(uint256 i=0; i<tokenId.length; i++) {
            require(!hasVotedToken[pid][tokenId[i]], "NFT used");

            hasVotedToken[pid][tokenId[i]] = true;
            votes[pid][choiceId]++;
            votedOnByTokenId[pid][tokenId[i]] = choiceId;
            userVotesByPhase[pid][msg.sender].push(tokenId[i]);
            isUserVotesByTokenId[pid][msg.sender][tokenId[i]] = true;

            if(nft.ownerOf(tokenId[i]) == msg.sender) {
                uint[] memory tokenIds = new uint256[](1);
                tokenIds[0] = tokenId[i];
                lockContract.lockNFTs(tokenIds, msg.sender);
            } else if(userBribesAcceptedForDirectional[pid][tokenId[i]] && userCurreptedBribesTokenAllow[pid][msg.sender][tokenId[i]]) {
                userBribesAcceptedForDirectional[pid][tokenId[i]] = false;
            } else {
                require(false, "Not Allowed");
            }
            emit VoteCast(pid, choiceId, msg.sender, tokenId[i]);
        }
    }

    function consumeTokenVote(address staker, uint256 pid, uint256 tokenId) external {
        require(msg.sender == briberyContract, "Only bribe contract");
        if(hasVotedToken[pid][tokenId] == true) {
            votes[pid][votedOnByTokenId[pid][tokenId]]--;
        } else {
            hasVotedToken[pid][tokenId] = true;
            uint[] memory tokenIds = new uint256[](1);
            tokenIds[0] = tokenId;
            lockContract.lockNFTs(tokenIds, staker);
        }
    }

    function addBribedVotes(
        uint256 pid,
        address staker,
        uint256 choiceId,
        uint256 tokenId
    ) external {
        require(msg.sender == briberyContract, "Only bribe contract");
        votes[pid][choiceId]++;
        votedOnByTokenId[pid][tokenId] = choiceId;
        userDirectionalBribes[pid][staker].push(tokenId);
        userBribesAccepted[pid][tokenId] = true;
        emit BribeVote(pid, choiceId, staker, tokenId);

        if (!hasBribed[pid][staker]) {
            hasBribed[pid][staker] = true;
            bribedUsers[pid].push(staker);
        }
        emit VotesBribed(pid, choiceId, tokenId);
    }

    function tally(uint256 pid, uint256 choiceCount) external onlyAdmin {
        Proposal storage p = proposals[pid];
        require(block.timestamp > p.end && !p.tallied && !p.cancelled, "Cannot tally now");
        uint256 maxVotes;
        for (uint256 i = 0; i < choiceCount; i++) {
            if (votes[pid][i] > maxVotes) {
                maxVotes = votes[pid][i];
                p.winning = i;
            }
        }
        if(maxVotes == 0) {
            PHASE2_PERIOD_OLD = PHASE2_PERIOD;
            PHASE2_PERIOD = 0;
        }
        p.tallied = true;
        emit ProposalTallied(pid, p.winning);
    }

    function _authorizeUpgrade(address) internal override onlyAdmin {}

    function updateDirectionalBribe(
        uint256 pid,
        address staker,
        address proposer,
        uint256 tokenId
    ) external {
        require(msg.sender == briberyContract, "Only bribe contract");
        if(hasVotedToken[pid][tokenId] == true) {
            votes[pid][votedOnByTokenId[pid][tokenId]]--;
            hasVotedToken[pid][tokenId] = false;
            emit BribeVote(pid, 0, address(0), tokenId);
        } else {
            uint[] memory tokenIds = new uint256[](1);
            tokenIds[0] = tokenId;
            lockContract.lockNFTs(tokenIds, staker);
        }
        userCurreptedBribes[pid][staker].push(tokenId);
        
        userBribesAccepted[pid][tokenId] = true;
        userBribesAcceptedForDirectional[pid][tokenId] = true;
        userCurreptedBribesTokenAllow[pid][proposer][tokenId] = true;
    }

    uint256 public PHASE2_PERIOD = 5 days;
    function updatePhase2Interval(uint256 _newDays) external onlyAdmin {
        require(_newDays > 1 days, "Inavlid Interval");
        PHASE2_PERIOD_OLD = _newDays;
        PHASE2_PERIOD = _newDays;
    }
    uint256 internal PHASE2_PERIOD_OLD = PHASE2_PERIOD;

    function updateVoteingEndTime(uint256 pid) external onlyAdmin {
        Proposal storage p = proposals[pid];
        p.end = block.timestamp;
    }

    address public soulSociety;
    event StakeContractUpdated(address _address);

    function updateSoulSocietyContract(address _address) external onlyAdmin {
        require(_address != address(0), "Invalid Address");
        soulSociety = _address;
        emit StakeContractUpdated(_address);
    }
}