// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Interface body reproduced from NEIN-BIN-ABI-20261229.sol
// (sha256 ff2ef31b2572e5fa8efafea6d9b4b6eae54372312ebf1bd596b9f9d1e648835f).

/// @title L=18 Earth ~1 m^2 tiles, 6-regular CASPr interior
interface IEinTileBaseV2 {
    function mint(address to, uint64 tileId18, uint256 parentId, uint8 mask6) external payable;

    /// @notice Legal 6-neighbour only, 5 slots max.
    function expand(uint256 tokenId, uint8 slot, uint64 childTile18) external payable;

    function tile(uint256 tokenId) external view returns (uint64 tileId18, uint256 parentId, uint8 mask6);

    /// @notice ERC-6551 token bound account of `tokenId`.
    function account(uint256 tokenId) external view returns (address);

    function treasury() external view returns (address);

    function licence() external pure returns (string memory);
}
