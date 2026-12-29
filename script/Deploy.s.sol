// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script} from "forge-std/Script.sol";
import {EinPaperProofNFT} from "../src/EinPaperProofNFT.sol";
import {EinTileBaseV2} from "../src/EinTileBaseV2.sol";

/// @title Sepolia deployment of the two EIN Paper-to-NFT v2 contracts
/// @notice Reviewable reference for the launch. Its configuration is constants only: it reads no environment
/// variable and does not depend on which address runs it. The launch itself is carried out by the network's
/// deployer through its factory, with these same constructor arguments.
contract Deploy is Script {
    /// @notice Chain the brief names: Ethereum Sepolia.
    uint256 public constant CHAIN_ID = 11_155_111;
    /// @notice Owner of both contracts: the House Safe address of the brief.
    address public constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    /// @notice Treasury of both contracts: the same House Safe address.
    address public constant TREASURY = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    /// @notice Paper proof mint price: the brief's example value.
    uint256 public constant PAPER_MINT_PRICE = 0.005 ether;
    /// @notice Tile mint and expansion price: the same value, as the brief gives the tile no other.
    uint256 public constant TILE_MINT_PRICE = 0.005 ether;

    /// @notice `run` was started on a chain other than `CHAIN_ID`.
    error WrongChain(uint256 actual, uint256 expected);

    function run() external returns (EinPaperProofNFT paper, EinTileBaseV2 tiles) {
        if (block.chainid != CHAIN_ID) revert WrongChain(block.chainid, CHAIN_ID);
        vm.startBroadcast();
        (paper, tiles) = deploy();
        vm.stopBroadcast();
    }

    /// @notice Deploys both contracts with the constants above. Has no chain check of its own, so tests can call it.
    function deploy() public returns (EinPaperProofNFT paper, EinTileBaseV2 tiles) {
        paper = new EinPaperProofNFT(OWNER, TREASURY, PAPER_MINT_PRICE);
        tiles = new EinTileBaseV2(OWNER, TREASURY, TILE_MINT_PRICE);
    }
}
