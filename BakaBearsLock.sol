// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/access/AccessControlUpgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/proxy/utils/Initializable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/proxy/utils/UUPSUpgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/token/ERC721/IERC721Upgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/token/ERC20/IERC20Upgradeable.sol";

interface ISoulSociety{
    function deposit(uint256 phase, address _user, uint256[] memory _tokenIds) external;
}

interface IVoting {
    function currentPhase() external view returns (uint256);
}

/**
 * @title BakaBearsLock
 * @dev Simple lock/free system with UUPS upgradeability
 */
contract BakaBearsLock is Initializable, UUPSUpgradeable {
    AccessControlUpgradeable public roles;
    IERC721Upgradeable public nft;

    mapping(uint256 => address) public lockedOwner;
    mapping(uint256 => bool) public isLocked;
    mapping(uint256 => bool) public lostToSoul;

    event NFTLocked(address indexed user, uint256 tokenId);
    event NFTUnlocked(address indexed user, uint256 tokenId);
    event NFTLost(address indexed user, uint256 tokenId);

    function initialize(address rolesAddress, address nftAddress) public initializer {
        __UUPSUpgradeable_init();
        roles = AccessControlUpgradeable(rolesAddress);
        nft = IERC721Upgradeable(nftAddress);
    }

    modifier onlyAdmin() {
        require(
            roles.hasRole(roles.DEFAULT_ADMIN_ROLE(), msg.sender),
            "BakaBearsLock: caller is not admin"
        );
        _;
    }

    /// @notice Lock multiple NFTs in one call
    function lockNFTs(uint256[] calldata tokenIds, address _user) external {
        require(msg.sender == votingContract, "Invalid caller");
        uint256 len = tokenIds.length;
        require(len > 0, "No tokenIds");
        uint phase = IVoting(votingContract).currentPhase();

        for (uint256 i = 0; i < len; i++) {
            uint256 tokenId = tokenIds[i];
            require(!isLocked[tokenId], "Already locked");
            // pull the NFT into this contract
            nft.transferFrom(_user, address(this), tokenId);
            lockedOwner[tokenId] = _user;
            isLocked[tokenId] = true;
            emit NFTLockedWithPhase(phase-1, _user, tokenId);
        }
    }

    /// @notice Unlock multiple NFTs in one call
    function unlockNFTs(uint256[] calldata tokenIds) external onlyAdmin {
        uint256 len = tokenIds.length;
        require(len > 0, "No tokenIds");
        uint phase = IVoting(votingContract).currentPhase();

        uint256 length = 50;
        if(tokenIds.length < 50) {
            length = tokenIds.length;
        }

        for (uint256 i = 0; i < length; i++) {
            uint256 tokenId = tokenIds[i];
            require(isLocked[tokenId], "Not locked");
            //require(msg.sender == lockedOwner[tokenId], "Not owner");
            require(!lostToSoul[tokenId], "NFT lost");
            isLocked[tokenId] = false;
            // send NFT back to its owner
            nft.transferFrom(address(this), lockedOwner[tokenId], tokenId);
            emit NFTUnLockedWithPhase(phase-1 ,lockedOwner[tokenId], tokenId);
            lockedOwner[tokenId] = address(0);
        }
    }

    function transferToSoulSociety(uint256[] memory tokenId) external onlyAdmin {
        uint256 len = tokenId.length;
        require(len > 0 && len < 51, "No tokenIds");
        
        uint phase = IVoting(votingContract).currentPhase();
        nft.setApprovalForAll(soulSociety, true);

        uint256 length = 50;
        if(tokenId.length < 50) {
            length = tokenId.length;
        }

        for (uint256 i = 0; i < length; i++) {
            require(isLocked[tokenId[i]], "Not locked");
            uint[] memory tokenIds = new uint256[](1);
            tokenIds[0] = tokenId[i];
            ISoulSociety(soulSociety).deposit(phase-1, lockedOwner[tokenId[i]], tokenIds);
            isLocked[tokenId[i]] = false;
            lockedOwner[tokenId[i]] = address(0);
        }
        // emit NFTLost(lockedOwner[tokenId], tokenId);
    }

    function _authorizeUpgrade(address) internal override onlyAdmin {}

    address public votingContract;
    event VotingContractUpdated(address _address);

    function updateVotingContract(address _address) external onlyAdmin {
        require(_address != address(0), "Invalid Address");
        votingContract = _address;
        emit VotingContractUpdated(_address);
    }

    address public soulSociety;
    event StakeContractUpdated(address _address);

    function updateSoulSocietyContract(address _address) external onlyAdmin {
        require(_address != address(0), "Invalid Address");
        soulSociety = _address;
        emit StakeContractUpdated(_address);
    }

    event NFTLockedWithPhase(uint phase, address _user, uint tokenId);
    event NFTUnLockedWithPhase(uint phase, address _user, uint tokenId);
    event UpdateNFT(address _nft);

    function updateBakaNFT(address _address) external onlyAdmin {
        require(_address != address(0), "Invalid Address");
        nft = IERC721Upgradeable(_address);
        emit UpdateNFT(_address);
    }
}