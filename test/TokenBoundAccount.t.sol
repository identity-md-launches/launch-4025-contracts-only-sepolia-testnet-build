// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {EinTileBaseV2} from "../src/EinTileBaseV2.sol";
import {ERC6551RegistryCode, IERC6551Registry} from "./utils/ERC6551RegistryCode.sol";

/// @dev Test-only ERC6551 footer reader. This does not substitute for testing the owner's live PSTAccount.
contract AccountFooterReader {
    function token() public view returns (uint256 chainId, address collection, uint256 tokenId) {
        bytes memory footer = new bytes(96);
        assembly ("memory-safe") {
            extcodecopy(address(), add(footer, 32), sub(extcodesize(address()), 96), 96)
        }
        return abi.decode(footer, (uint256, address, uint256));
    }

    function owner() external view returns (address) {
        (uint256 chainId, address collection, uint256 tokenId) = token();
        if (chainId != block.chainid) return address(0);
        return IERC721(collection).ownerOf(tokenId);
    }
}

contract TokenBoundAccountTest is Test {
    address internal constant SAFE = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    address internal constant REGISTRY = 0x000000006551c19487814612e58FE06813775758;
    uint256 internal constant PRICE = 0.005 ether;
    EinTileBaseV2 internal tiles;
    AccountFooterReader internal implementation;
    address internal alice;
    address internal bob;

    function setUp() public {
        vm.chainId(11_155_111);
        vm.etch(REGISTRY, ERC6551RegistryCode.RUNTIME);
        tiles = new EinTileBaseV2(SAFE, SAFE, PRICE);
        implementation = new AccountFooterReader();
        vm.prank(SAFE);
        tiles.setAccountImplementation(address(implementation));
        alice = makeAddr("account-alice");
        bob = makeAddr("account-bob");
        vm.deal(alice, 1 ether);
        vm.deal(bob, 1 ether);
    }

    function _create(uint256 id) private returns (address) {
        return IERC6551Registry(REGISTRY)
            .createAccount(address(implementation), bytes32(0), block.chainid, address(tiles), id);
    }

    function test_counterfactualAccountDeploysToPredictionAndFollowsHolder() public {
        address predicted = tiles.account(1);
        assertEq(predicted.code.length, 0);
        vm.prank(bob);
        address created = _create(1);
        assertEq(created, predicted);
        assertEq(created.code.length, 173);
        (uint256 chainId, address collection, uint256 tokenId) = AccountFooterReader(created).token();
        assertEq(chainId, 11_155_111);
        assertEq(collection, address(tiles));
        assertEq(tokenId, 1);
        vm.prank(alice);
        tiles.mint{value: PRICE}(alice, 18, 0, 0);
        assertEq(AccountFooterReader(created).owner(), alice);
        bytes32 runtimeHash = created.codehash;
        vm.prank(alice);
        tiles.transferFrom(alice, bob, 1);
        assertEq(tiles.account(1), predicted);
        assertEq(created.codehash, runtimeHash);
        assertEq(AccountFooterReader(created).owner(), bob);
        vm.prank(bob);
        tiles.expand{value: PRICE}(1, 5, 19);
        address childAccount = _create(2);
        assertTrue(childAccount != created);
        assertEq(childAccount, tiles.account(2));
        assertEq(AccountFooterReader(childAccount).owner(), bob);
        assertEq(AccountFooterReader(created).owner(), bob);
        assertEq(tiles.account(1), predicted);
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_registryAndFooterAgreeAcrossChainAndFullTokenDomains(uint64 chainId, uint256 tokenId) public {
        // Foundry's chainId cheatcode accepts uint64; token ids retain their entire uint256 domain.
        vm.chainId(chainId);
        address predicted = tiles.account(tokenId);
        assertEq(
            predicted,
            IERC6551Registry(REGISTRY).account(address(implementation), bytes32(0), chainId, address(tiles), tokenId)
        );
        assertEq(_create(tokenId), predicted);
        (uint256 storedChain, address storedCollection, uint256 storedId) = AccountFooterReader(predicted).token();
        assertEq(storedChain, chainId);
        assertEq(storedCollection, address(tiles));
        assertEq(storedId, tokenId);
        bytes32 runtimeHash = predicted.codehash;
        assertEq(_create(tokenId), predicted, "registry creation must be idempotent");
        assertEq(predicted.codehash, runtimeHash);
        assertEq(tiles.totalSupply(), 0, "account creation must not mint a tile");
    }

    function test_predictionNeedsNeitherRegistryCodeNorAMintedToken() public {
        address predicted = tiles.account(type(uint256).max);
        vm.etch(REGISTRY, hex"");
        assertEq(tiles.account(type(uint256).max), predicted);
        vm.etch(REGISTRY, hex"60006000fd");
        assertEq(tiles.account(type(uint256).max), predicted);
        assertEq(predicted.code.length, 0);
        assertEq(tiles.totalSupply(), 0);
    }

    function test_eachAccountDomainComponentSeparatesAddresses() public {
        address original = tiles.account(1);
        assertTrue(original != tiles.account(2));
        vm.chainId(1);
        assertTrue(original != tiles.account(1));
        vm.chainId(11_155_111);
        assertEq(original, tiles.account(1));
        EinTileBaseV2 other = new EinTileBaseV2(SAFE, SAFE, PRICE);
        vm.prank(SAFE);
        other.setAccountImplementation(address(implementation));
        assertTrue(original != other.account(1));
        AccountFooterReader secondImplementation = new AccountFooterReader();
        assertTrue(
            original
                != IERC6551Registry(REGISTRY)
                    .account(address(secondImplementation), bytes32(0), block.chainid, address(tiles), 1)
        );
        assertTrue(
            original
                != IERC6551Registry(REGISTRY)
                    .account(address(implementation), bytes32(uint256(1)), block.chainid, address(tiles), 1)
        );
    }
}
