// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {ERC1155} from "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";
import {ERC1155Supply} from "@openzeppelin/contracts/token/ERC1155/extensions/ERC1155Supply.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title BakaItemNFTs
 * @notice ERC1155 collection where each token ID can have a unique metadata URI.
 * @dev Includes burn, mint (single/batch), and per-token URI management.
 */
contract BakaItemNFTs is ERC1155, Ownable, ERC1155Supply {
    // Mapping from token ID => custom URI
    mapping(uint256 => string) private _tokenURIs;

    constructor(address initialOwner) ERC1155("") Ownable(initialOwner) {}

    /*//////////////////////////////////////////////////////////////
                            MINTING
    //////////////////////////////////////////////////////////////*/

    /**
     * @notice Mint a single token with optional custom URI.
     */
    function mint(
        address account,
        uint256 id,
        uint256 amount,
        bytes memory data,
        string memory tokenURI_
    ) public onlyOwner {
        _mint(account, id, amount, data);
        _setTokenURI(id, tokenURI_);
    }

    /**
     * @notice Mint multiple tokens (batch) with different URIs.
     */
    function mintBatchWithURIs(
        address to,
        uint256[] memory ids,
        uint256[] memory amounts,
        string[] memory uris,
        bytes memory data
    ) public onlyOwner {
        require(ids.length == uris.length, "URIs length mismatch");
        _mintBatch(to, ids, amounts, data);
        for (uint256 i = 0; i < ids.length; i++) {
            _setTokenURI(ids[i], uris[i]);
        }
    }

    /*//////////////////////////////////////////////////////////////
                            BURNING
    //////////////////////////////////////////////////////////////*/

    /**
     * @notice Burn a specific token ID and amount.
     * @dev Owner or token holder can burn.
     */
    function burn(address account, uint256 id, uint256 amount) public {
        require(
            msg.sender == account || msg.sender == owner(),
            "Not authorized to burn"
        );
        _burn(account, id, amount);
    }

    /**
     * @notice Burn multiple token IDs in a single transaction.
     * @dev Owner or token holder can burn.
     */
    function burnBatch(address account, uint256[] memory ids, uint256[] memory amounts) public {
        require(
            msg.sender == account || msg.sender == owner(),
            "Not authorized to burn"
        );
        _burnBatch(account, ids, amounts);
    }

    /*//////////////////////////////////////////////////////////////
                            METADATA
    //////////////////////////////////////////////////////////////*/

    /**
     * @notice Get token URI for a specific ID.
     */
    function uri(uint256 id) public view override returns (string memory) {
        string memory custom = _tokenURIs[id];
        if (bytes(custom).length > 0) {
            return custom;
        }
        return super.uri(id);
    }

    /**
     * @notice Set or update the URI for a given token ID.
     */
    function _setTokenURI(uint256 id, string memory newuri) internal {
        _tokenURIs[id] = newuri;
    }

    /*//////////////////////////////////////////////////////////////
                            INTERNAL OVERRIDES
    //////////////////////////////////////////////////////////////*/

    function _update(
        address from,
        address to,
        uint256[] memory ids,
        uint256[] memory values
    ) internal override(ERC1155, ERC1155Supply) {
        super._update(from, to, ids, values);
    }
}
