// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/access/AccessControlUpgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/proxy/utils/Initializable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/proxy/utils/UUPSUpgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/token/ERC721/IERC721Upgradeable.sol";
import "https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable/blob/release-v4.9/contracts/token/ERC20/IERC20Upgradeable.sol";

/**
 * @title WhitelistTokens
 * @dev Manage whitelisted tokens with UUPS upgradeability
 */
contract WhitelistTokens is Initializable, AccessControlUpgradeable, UUPSUpgradeable {
    bytes32 public constant WHITELIST_ADMIN = keccak256("WHITELIST_ADMIN");

    mapping(address => bool) public rewardWhitelist;
    mapping(address => bool) public bribeWhitelist;

    function initialize(address admin) public initializer {
        __AccessControl_init();
        __UUPSUpgradeable_init();
        _setupRole(DEFAULT_ADMIN_ROLE, admin);
        _setupRole(WHITELIST_ADMIN, admin);
    }

    function addRewardToken(address token) external onlyRole(WHITELIST_ADMIN) {
        rewardWhitelist[token] = true;
    }
    function removeRewardToken(address token) external onlyRole(WHITELIST_ADMIN) {
        rewardWhitelist[token] = false;
    }
    function addBribeToken(address token) external onlyRole(WHITELIST_ADMIN) {
        bribeWhitelist[token] = true;
    }
    function removeBribeToken(address token) external onlyRole(WHITELIST_ADMIN) {
        bribeWhitelist[token] = false;
    }

    function _authorizeUpgrade(address) internal override onlyRole(DEFAULT_ADMIN_ROLE) {}
}