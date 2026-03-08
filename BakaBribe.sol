// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/access/AccessControlUpgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/proxy/utils/Initializable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/proxy/utils/UUPSUpgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/token/ERC721/IERC721Upgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/token/ERC20/IERC20Upgradeable.sol";
import "./WhitelistTokens.sol";
import "./VotingContract.sol";

/**
 * @title BriberyContract
 * @dev UUPS upgradeable bribery with on-chain vote updates
 */
contract BriberyContract is Initializable, AccessControlUpgradeable, UUPSUpgradeable {
    WhitelistTokens public whitelist;
    VotingContract public votingContract;
    IERC721Upgradeable public nft;

    struct Offer {
        address briber;
        address accepter;
        address[] tokens;
        uint256[] amounts;
        uint256[] choiceIds;
        uint256[] tokenIds;
        uint256 proposalId;
        bool active;
        bool anyAccepted;
        bool isBribeDirectionalType;
    }

    Offer[] public offers;

    event BribeOffered(uint256 offerId, address briber, address accepter, uint256 proposalId, Offer o);
    event BribeAccepted(uint256 offerId, address staker, Offer o);
    event BribeCancelled(uint256 offerId);

    function initialize(address admin, address whitelistAddr, address votingAddr, address nftAddr) public initializer {
        __AccessControl_init();
        __UUPSUpgradeable_init();
        _setupRole(DEFAULT_ADMIN_ROLE, admin);
        whitelist = WhitelistTokens(whitelistAddr);
        votingContract = VotingContract(votingAddr);
        nft = IERC721Upgradeable(nftAddr);
    }

    function setNFTAddress(address _nftAddress) external onlyRole(DEFAULT_ADMIN_ROLE) {
        nft = IERC721Upgradeable(_nftAddress);
    }

    function createOffer(
        uint256 proposalId,
        address accepter,
        address[] calldata tokens,
        uint256[] calldata amounts,
        uint256[] calldata choiceIds,
        uint256[] calldata tokenIds,
        bool isBribeDirectionalType
    ) external {
        uint propId = proposalId;
        (, uint256 start, uint256 end, , , ,) = votingContract.proposals(proposalId);
        require(block.timestamp >= start && block.timestamp <= end, "Not in voting period");
        require(accepter != msg.sender, "Invalid acceptor");
        require(tokens.length == amounts.length && tokenIds.length == choiceIds.length, "Length mismatch");
        for (uint256 i = 0; i < tokens.length; i++) {
            require(whitelist.bribeWhitelist(tokens[i]), "Token not whitelisted");
            IERC20Upgradeable(tokens[i]).transferFrom(msg.sender, address(this), amounts[i]);
        }
        for (uint256 i = 0; i < tokenIds.length; i++) {
            require(votingContract.userBribesAccepted(propId, tokenIds[i]) == false, "NFT Already bribed");
        }

        offers.push(
            Offer(msg.sender, accepter, tokens, amounts, choiceIds, tokenIds, propId, true, false, isBribeDirectionalType)
        );
        emit BribeOffered(offers.length - 1, msg.sender, accepter, propId, offers[offers.length - 1]);
    }

    function cancelOffer(uint256 offerId) external {
        Offer storage o = offers[offerId];
        require(o.active && !o.anyAccepted, "Cannot cancel");
        require(msg.sender == o.briber || msg.sender == o.accepter, "Only briber can cancle");
        o.active = false;
        for (uint256 i = 0; i < o.tokens.length; i++) {
            IERC20Upgradeable(o.tokens[i]).transfer(o.briber, o.amounts[i]);
        }
        emit BribeCancelled(offerId);
    }

    function acceptOffer(uint256 offerId) external {
        Offer storage o = offers[offerId];
        // require(o.active && votingContract.currentPhase() == o.proposalId, "Offer closed");
        require(o.accepter == msg.sender, "Only accepter can accept");
        o.anyAccepted = true;
        o.active = false;
        for (uint256 i = 0; i < o.tokens.length; i++) {
            IERC20Upgradeable(o.tokens[i]).transfer(msg.sender, o.amounts[i]);
        }
    
        for (uint256 i = 0; i < o.tokenIds.length; i++) {
            require(votingContract.isUserVotesByTokenId(o.proposalId, msg.sender, o.tokenIds[i]) || nft.ownerOf(o.tokenIds[i]) == msg.sender, "NFT not found");
            require(!votingContract.userBribesAccepted(o.proposalId, o.tokenIds[i]), "Already Bribe Accepted");

            if(o.isBribeDirectionalType) {
                votingContract.consumeTokenVote(msg.sender, o.proposalId, o.tokenIds[i]);
                votingContract.addBribedVotes(o.proposalId, msg.sender, o.choiceIds[i], o.tokenIds[i]);
            } else {
                votingContract.updateDirectionalBribe(o.proposalId, msg.sender, o.briber, o.tokenIds[i]);
            }
        }
        emit BribeAccepted(offerId, msg.sender, o);
    }

    function _authorizeUpgrade(address) internal override onlyRole(DEFAULT_ADMIN_ROLE) {}
}