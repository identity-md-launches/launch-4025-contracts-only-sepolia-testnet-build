// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC721Metadata} from "@openzeppelin/contracts/token/ERC721/extensions/IERC721Metadata.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {IERC2981} from "@openzeppelin/contracts/interfaces/IERC2981.sol";
import {IERC4906} from "@openzeppelin/contracts/interfaces/IERC4906.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {EinNonCustodial721} from "../src/EinNonCustodial721.sol";
import {EinTileBaseV2} from "../src/EinTileBaseV2.sol";
import {IEinTileBaseV2} from "../src/interfaces/IEinTileBaseV2.sol";
import {ERC6551RegistryCode, IERC6551Registry} from "./utils/ERC6551RegistryCode.sol";
import {
    RejectingTreasury,
    ReenteringTreasury,
    GoodReceiver,
    NotAReceiver,
    ReenteringTileHolder,
    MockAccountImplementation,
    FeedingReceiver,
    FeedingTreasury,
    Bits
} from "./utils/Helpers.sol";

contract EinTileBaseV2Test is Test {
    address internal constant SAFE = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 internal constant PRICE = 0.005 ether;
    uint64 internal constant MAX_TILES = 732_433_546_689_075;
    address internal constant REGISTRY = 0x000000006551c19487814612e58FE06813775758;

    EinTileBaseV2 internal tiles;
    MockAccountImplementation internal accountImpl;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        tiles = new EinTileBaseV2(SAFE, SAFE, PRICE);
        accountImpl = new MockAccountImplementation();
        vm.etch(REGISTRY, ERC6551RegistryCode.RUNTIME);
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
    }

    // ------------------------------------------------------------------ helpers

    function _mintRoot(address minter, uint64 tileId18, uint8 mask6) internal returns (uint256 id) {
        id = tiles.totalSupply() + 1;
        vm.prank(minter);
        tiles.mint{value: PRICE}(minter, tileId18, 0, mask6);
    }

    function _expand(address holder, uint256 tokenId, uint8 slot, uint64 child) internal returns (uint256 id) {
        id = tiles.totalSupply() + 1;
        vm.prank(holder);
        tiles.expand{value: PRICE}(tokenId, slot, child);
    }

    function _mask(uint256 tokenId) internal view returns (uint8 mask6) {
        (,, mask6) = tiles.tile(tokenId);
    }

    // ------------------------------------------------------------------ construction and constants

    function test_collectionStartsEmptyWithBriefParameters() public view {
        assertEq(tiles.name(), "EIN Tile Base v2");
        assertEq(tiles.symbol(), "EINTB");
        assertEq(tiles.totalSupply(), 0);
        assertEq(tiles.owner(), SAFE);
        assertEq(tiles.treasury(), SAFE);
        assertEq(tiles.mintPrice(), PRICE);
        assertEq(tiles.MAX_TILES(), 732433546689075);
        assertEq(uint256(tiles.MAX_TILES()), 205 * uint256(3_572_846_569_215), "205 * c14");
        assertEq(tiles.MAX_EXPANSIONS(), 5);
        assertEq(tiles.BUNDLED_BIT(), 1);
        assertEq(tiles.MASK6_ALL(), 63);
        assertEq(tiles.NO_PARENT(), 0);
        assertEq(tiles.ERC6551_REGISTRY(), REGISTRY);
        assertEq(tiles.ACCOUNT_SALT(), bytes32(0));
        assertEq(tiles.accountImplementation(), address(0));
        assertEq(address(tiles).balance, 0);
    }

    function test_licenceIsTheExactString() public view {
        assertEq(tiles.licence(), "CC BY-NC 4.0; commercial licensing on application");
    }

    function test_constructorRejectsZeroOwnerAndZeroTreasury() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableInvalidOwner.selector, address(0)));
        new EinTileBaseV2(address(0), SAFE, PRICE);
        vm.expectRevert(EinNonCustodial721.ZeroTreasury.selector);
        new EinTileBaseV2(SAFE, address(0), PRICE);
    }

    function test_ownerIsTheArgumentNotTheDeployer() public {
        vm.prank(bob);
        EinTileBaseV2 other = new EinTileBaseV2(alice, SAFE, PRICE);
        assertEq(other.owner(), alice);
    }

    function test_supportsTheRequestedInterfaces() public view {
        assertTrue(tiles.supportsInterface(type(IERC165).interfaceId));
        assertTrue(tiles.supportsInterface(type(IERC721).interfaceId));
        assertTrue(tiles.supportsInterface(type(IERC721Metadata).interfaceId));
        assertTrue(tiles.supportsInterface(type(IERC2981).interfaceId));
        assertTrue(tiles.supportsInterface(bytes4(0x49064906)));
        assertFalse(tiles.supportsInterface(bytes4(0xffffffff)));
    }

    // ------------------------------------------------------------------ mint

    function test_mintRecordsTileAndForwardsExactPrice() public {
        uint256 safeBefore = SAFE.balance;
        vm.expectEmit(true, true, true, true, address(tiles));
        emit EinTileBaseV2.TileMinted(1, 123_456, 0, 0x22, bob);
        vm.expectEmit(true, true, true, true, address(tiles));
        emit IERC721.Transfer(address(0), bob, 1);
        vm.expectEmit(true, true, true, true, address(tiles));
        emit EinNonCustodial721.TreasuryForwarded(alice, SAFE, PRICE);
        vm.prank(alice);
        tiles.mint{value: PRICE}(bob, 123_456, 0, 0x22);

        (uint64 tileId18, uint256 parentId, uint8 mask6) = tiles.tile(1);
        assertEq(tileId18, 123_456);
        assertEq(parentId, 0);
        assertEq(mask6, 0x22);
        assertEq(tiles.ownerOf(1), bob);
        assertEq(tiles.tokenOfTile(123_456), 1);
        assertEq(tiles.totalSupply(), 1);
        assertEq(tiles.expansionsOf(1), 0);
        assertEq(address(tiles).balance, 0);
        assertEq(SAFE.balance - safeBefore, PRICE);
    }

    function test_tokenIdsAreSequentialFromOne() public {
        assertEq(_mintRoot(alice, 10, 0), 1);
        assertEq(_mintRoot(bob, 20, 0), 2);
        assertEq(_expand(alice, 1, 3, 30), 3);
        assertEq(tiles.ownerOf(1), alice);
        assertEq(tiles.ownerOf(2), bob);
        assertEq(tiles.ownerOf(3), alice);
        assertEq(tiles.totalSupply(), 3);
        // Tile zero is a real tile and id zero is never a token.
        _mintRoot(alice, 0, 0);
        assertEq(tiles.tokenOfTile(0), 4);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 0));
        tiles.tile(0);
    }

    // (c) tile id bound

    function test_mintRevertsAtAndAboveTheTileBound() public {
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOutOfRange.selector, MAX_TILES));
        tiles.mint{value: PRICE}(alice, MAX_TILES, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOutOfRange.selector, MAX_TILES + 1));
        tiles.mint{value: PRICE}(alice, MAX_TILES + 1, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOutOfRange.selector, type(uint64).max));
        tiles.mint{value: PRICE}(alice, type(uint64).max, 0, 0);
        vm.stopPrank();
        assertEq(tiles.totalSupply(), 0);
        assertEq(address(tiles).balance, 0);
    }

    function test_mintAcceptsTheLastAndFirstTile() public {
        _mintRoot(alice, MAX_TILES - 1, 0);
        _mintRoot(alice, 0, 0);
        (uint64 last,,) = tiles.tile(1);
        (uint64 first,,) = tiles.tile(2);
        assertEq(last, MAX_TILES - 1);
        assertEq(first, 0);
    }

    function testFuzz_mintRevertsForTileAtOrAboveBound(uint64 tileId18, uint8 mask6) public {
        tileId18 = uint64(bound(tileId18, MAX_TILES, type(uint64).max));
        mask6 = uint8(bound(mask6, 0, 0x3f)) & 0x3e;
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOutOfRange.selector, tileId18));
        tiles.mint{value: PRICE}(alice, tileId18, 0, mask6);
    }

    function testFuzz_mintSucceedsBelowBound(uint64 tileId18, uint8 mask6) public {
        tileId18 = uint64(bound(tileId18, 0, MAX_TILES - 1));
        mask6 = uint8(bound(mask6, 0, 0x3f)) & 0x3e;
        uint256 safeBefore = SAFE.balance;
        uint256 id = _mintRoot(alice, tileId18, mask6);
        (uint64 storedTile, uint256 parentId, uint8 storedMask) = tiles.tile(id);
        assertEq(storedTile, tileId18);
        assertEq(parentId, 0);
        assertEq(storedMask, mask6);
        assertLe(Bits.popcount(storedMask), 6);
        assertEq(tiles.tokenOfTile(tileId18), id);
        assertEq(address(tiles).balance, 0);
        assertEq(SAFE.balance - safeBefore, PRICE);
    }

    function test_expandRevertsForChildAtOrAboveBound() public {
        _mintRoot(alice, 1, 0);
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOutOfRange.selector, MAX_TILES));
        tiles.expand{value: PRICE}(1, 1, MAX_TILES);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOutOfRange.selector, type(uint64).max));
        tiles.expand{value: PRICE}(1, 1, type(uint64).max);
        vm.stopPrank();
        assertEq(_mask(1), 0, "a failed expansion must not take the slot");
        assertEq(tiles.expansionsOf(1), 0);
    }

    function testFuzz_expandRevertsForChildAtOrAboveBound(uint64 child, uint8 slot) public {
        child = uint64(bound(child, MAX_TILES, type(uint64).max));
        slot = uint8(bound(slot, 1, 5));
        _mintRoot(alice, 1, 0);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOutOfRange.selector, child));
        tiles.expand{value: PRICE}(1, slot, child);
    }

    // occupancy

    function test_duplicateTileReverts() public {
        _mintRoot(alice, 77, 0);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOccupied.selector, uint64(77)));
        tiles.mint{value: PRICE}(bob, 77, 0, 0);

        // Still occupied after the token moves.
        vm.prank(alice);
        tiles.transferFrom(alice, bob, 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOccupied.selector, uint64(77)));
        tiles.mint{value: PRICE}(alice, 77, 0, 0x3e);
        assertEq(tiles.totalSupply(), 1);
    }

    function test_expandRevertsOnOccupiedChildTile() public {
        _mintRoot(alice, 1, 0);
        _mintRoot(bob, 2, 0);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOccupied.selector, uint64(2)));
        tiles.expand{value: PRICE}(1, 1, 2);
        // Not even onto its own tile.
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOccupied.selector, uint64(1)));
        tiles.expand{value: PRICE}(1, 1, 1);
        // A tile taken by an expansion cannot be minted either.
        _expand(alice, 1, 1, 3);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOccupied.selector, uint64(3)));
        tiles.mint{value: PRICE}(bob, 3, 0, 0);
    }

    function testFuzz_duplicateTileReverts(uint64 tileId18, uint8 maskA, uint8 maskB) public {
        tileId18 = uint64(bound(tileId18, 0, MAX_TILES - 1));
        _mintRoot(alice, tileId18, uint8(bound(maskA, 0, 0x3f)) & 0x3e);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOccupied.selector, tileId18));
        tiles.mint{value: PRICE}(bob, tileId18, 0, uint8(bound(maskB, 0, 0x3f)) & 0x3e);
    }

    // (d) mask

    function test_mintRejectsMaskWithBitsAboveSix() public {
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidMask.selector, uint8(0x40)));
        tiles.mint{value: PRICE}(alice, 1, 0, 0x40);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidMask.selector, uint8(0x80)));
        tiles.mint{value: PRICE}(alice, 1, 0, 0x80);
        // 0xfc has popcount 6 but is not a 6-neighbour mask; 0xff has popcount 8.
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidMask.selector, uint8(0xfc)));
        tiles.mint{value: PRICE}(alice, 1, 0, 0xfc);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidMask.selector, uint8(0xff)));
        tiles.mint{value: PRICE}(alice, 1, 0, 0xff);
        vm.stopPrank();
        // All five slot bits is the fullest mask a mint can carry; the sixth bit comes from `expand` alone.
        _mintRoot(alice, 1, 0x3e);
        assertEq(Bits.popcount(_mask(1)), 5);
    }

    function test_mintRejectsTheBundledBit() public {
        _mintRoot(alice, 100, 0);
        uint8[4] memory odd = [0x01, 0x03, 0x21, 0x3f];
        vm.startPrank(alice);
        for (uint256 i = 0; i < odd.length; ++i) {
            // Without a parent, and also from the parent's own holder.
            vm.expectRevert(EinTileBaseV2.BundledBitReserved.selector);
            tiles.mint{value: PRICE}(alice, 101, 0, odd[i]);
            vm.expectRevert(EinTileBaseV2.BundledBitReserved.selector);
            tiles.mint{value: PRICE}(alice, 101, 1, odd[i]);
        }
        vm.stopPrank();
        // A stranger cannot write the record `expand(1, 1, 101)` would write.
        vm.prank(bob);
        vm.expectRevert(EinTileBaseV2.BundledBitReserved.selector);
        tiles.mint{value: PRICE}(bob, 101, 1, 0x01);
        assertEq(tiles.totalSupply(), 1);
        assertEq(tiles.tokenOfTile(101), 0);

        // `expand` is the one writer of that record, and the tile was still free for it.
        uint256 child = _expand(alice, 1, 1, 101);
        (uint64 tileId18, uint256 parentId, uint8 mask6) = tiles.tile(child);
        assertEq(tileId18, 101);
        assertEq(parentId, 1);
        assertEq(mask6, 0x01);
    }

    function testFuzz_mintRejectsAnyMaskWithTheBundledBit(uint8 mask6, uint64 tileId18, bool withParent) public {
        _mintRoot(alice, MAX_TILES - 1, 0);
        mask6 = uint8(bound(mask6, 0, 0x3f)) | 0x01;
        tileId18 = uint64(bound(tileId18, 0, MAX_TILES - 2));
        vm.prank(alice);
        vm.expectRevert(EinTileBaseV2.BundledBitReserved.selector);
        tiles.mint{value: PRICE}(alice, tileId18, withParent ? 1 : 0, mask6);
        assertEq(address(tiles).balance, 0);
    }

    function testFuzz_mintRejectsMaskAboveSixBits(uint8 mask6) public {
        mask6 = uint8(bound(mask6, 0x40, 0xff));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidMask.selector, mask6));
        tiles.mint{value: PRICE}(alice, 1, 0, mask6);
    }

    // parent link declared at mint

    function test_mintWithParentRequiresExistingParent() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 1));
        tiles.mint{value: PRICE}(alice, 5, 1, 0);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, type(uint256).max));
        tiles.mint{value: PRICE}(alice, 5, type(uint256).max, 0);

        _mintRoot(alice, 5, 0);
        vm.expectEmit(true, true, true, true, address(tiles));
        emit EinTileBaseV2.TileMinted(2, 6, 1, 0x04, bob);
        vm.prank(alice);
        tiles.mint{value: PRICE}(bob, 6, 1, 0x04);
        (, uint256 parentId, uint8 mask6) = tiles.tile(2);
        assertEq(parentId, 1);
        assertEq(mask6, 0x04);
        assertEq(tiles.ownerOf(2), bob);
        // A declared parent link does not touch the parent: no slot is taken, no child is registered.
        assertEq(_mask(1), 0);
        assertEq(tiles.expansionsOf(1), 0);
        for (uint8 slot = 0; slot < 8; ++slot) {
            assertEq(tiles.childAt(1, slot), 0);
        }
    }

    function test_mintWithParentIsForTheParentsHolderOnly() public {
        _mintRoot(alice, 100, 0);

        // A stranger cannot attach a tile to alice's token, whatever the mask.
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, bob, 1));
        tiles.mint{value: PRICE}(bob, 101, 1, 0);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, bob, 1));
        tiles.mint{value: PRICE}(alice, 101, 1, 0x3e);
        // Nor can an approved operator, as with `expand`.
        vm.prank(alice);
        tiles.setApprovalForAll(bob, true);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, bob, 1));
        tiles.mint{value: PRICE}(bob, 101, 1, 0);
        // Nor the owner of the contract.
        vm.deal(SAFE, PRICE);
        vm.prank(SAFE);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, SAFE, 1));
        tiles.mint{value: PRICE}(SAFE, 101, 1, 0);
        assertEq(tiles.totalSupply(), 1);
        assertEq(tiles.tokenOfTile(101), 0);

        // So the tile is still free for the holder's own expansion.
        _expand(alice, 1, 1, 101);

        // The right moves with the token.
        vm.prank(alice);
        tiles.transferFrom(alice, bob, 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, alice, 1));
        tiles.mint{value: PRICE}(alice, 102, 1, 0);
        vm.prank(bob);
        tiles.mint{value: PRICE}(bob, 102, 1, 0);
        (, uint256 parentId, uint8 mask6) = tiles.tile(3);
        assertEq(parentId, 1);
        assertEq(mask6, 0);
    }

    function testFuzz_mintWithParentRejectsNonHolder(address caller, uint64 tileId18, uint8 mask6) public {
        vm.assume(caller != alice && caller != address(0));
        _mintRoot(alice, MAX_TILES - 1, 0);
        tileId18 = uint64(bound(tileId18, 0, MAX_TILES - 2));
        mask6 = uint8(bound(mask6, 0, 0x3f)) & 0x3e;
        vm.deal(caller, PRICE);
        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, caller, 1));
        tiles.mint{value: PRICE}(caller, tileId18, 1, mask6);
    }

    function test_noParentHasMoreThanFiveBundledChildren() public {
        _mintRoot(alice, 100, 0);
        for (uint8 slot = 1; slot <= 5; ++slot) {
            _expand(alice, 1, slot, 100 + slot);
        }
        // A sixth bundled child cannot be made by either route, even by the holder.
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.ExpansionLimitReached.selector, 1));
        tiles.expand{value: PRICE}(1, 1, 200);
        vm.expectRevert(EinTileBaseV2.BundledBitReserved.selector);
        tiles.mint{value: PRICE}(alice, 200, 1, 0x01);
        // A plain link from the holder is still possible, and is not bundled.
        tiles.mint{value: PRICE}(alice, 200, 1, 0);
        vm.stopPrank();

        uint256 bundled;
        for (uint256 id = 1; id <= tiles.totalSupply(); ++id) {
            (, uint256 parentId, uint8 mask6) = tiles.tile(id);
            if (parentId == 1 && mask6 & 0x01 != 0) ++bundled;
        }
        assertEq(bundled, 5);
        assertEq(tiles.expansionsOf(1), 5);
    }

    // ------------------------------------------------------------------ expand

    function test_expandMintsChildAndSetsSlotBit() public {
        _mintRoot(alice, 100, 0);
        uint256 safeBefore = SAFE.balance;

        vm.expectEmit(true, true, true, true, address(tiles));
        emit EinTileBaseV2.Expanded(1, 3, 2, 101);
        vm.expectEmit(true, true, true, true, address(tiles));
        emit IERC4906.MetadataUpdate(1);
        vm.expectEmit(true, true, true, true, address(tiles));
        emit IERC721.Transfer(address(0), alice, 2);
        vm.prank(alice);
        tiles.expand{value: PRICE}(1, 3, 101);

        assertEq(_mask(1), 0x08, "bit 3 set on the parent");
        assertEq(tiles.expansionsOf(1), 1);
        assertEq(tiles.childAt(1, 3), 2);
        (uint64 tileId18, uint256 parentId, uint8 mask6) = tiles.tile(2);
        assertEq(tileId18, 101);
        assertEq(parentId, 1);
        assertEq(mask6, 0x01, "child carries the bundled bit");
        assertEq(tiles.ownerOf(2), alice);
        assertEq(tiles.tokenOfTile(101), 2);
        assertEq(address(tiles).balance, 0);
        assertEq(SAFE.balance - safeBefore, PRICE);
    }

    function test_expandOnlyByCurrentHolder() public {
        _mintRoot(alice, 100, 0);
        // A stranger, the contract owner and an approved operator are all refused.
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, bob, 1));
        tiles.expand{value: PRICE}(1, 1, 101);
        vm.deal(SAFE, 1 ether);
        vm.prank(SAFE);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, SAFE, 1));
        tiles.expand{value: PRICE}(1, 1, 101);
        vm.prank(alice);
        tiles.approve(bob, 1);
        vm.prank(alice);
        tiles.setApprovalForAll(bob, true);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, bob, 1));
        tiles.expand{value: PRICE}(1, 1, 101);

        // After a transfer the right moves with the token.
        vm.prank(alice);
        tiles.transferFrom(alice, bob, 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, alice, 1));
        tiles.expand{value: PRICE}(1, 1, 101);
        _expand(bob, 1, 1, 101);
        assertEq(tiles.ownerOf(2), bob);
    }

    function testFuzz_expandRejectsNonHolder(address caller, uint8 slot) public {
        vm.assume(caller != alice);
        slot = uint8(bound(slot, 1, 5));
        _mintRoot(alice, 100, 0);
        vm.deal(caller, PRICE);
        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, caller, 1));
        tiles.expand{value: PRICE}(1, slot, 101);
    }

    function test_expandRevertsForUnmintedToken() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 9));
        tiles.expand{value: PRICE}(9, 1, 101);
    }

    function test_expandRejectsSlotZero() public {
        _mintRoot(alice, 100, 0);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidSlot.selector, uint8(0)));
        tiles.expand{value: PRICE}(1, 0, 101);
        assertEq(_mask(1), 0);
    }

    function test_expandRejectsSlotsAboveFive() public {
        _mintRoot(alice, 100, 0);
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidSlot.selector, uint8(6)));
        tiles.expand{value: PRICE}(1, 6, 101);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidSlot.selector, uint8(7)));
        tiles.expand{value: PRICE}(1, 7, 101);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidSlot.selector, uint8(8)));
        tiles.expand{value: PRICE}(1, 8, 101);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidSlot.selector, uint8(255)));
        tiles.expand{value: PRICE}(1, 255, 101);
        vm.stopPrank();
    }

    function testFuzz_expandRejectsSlotOutsideOneToFive(uint8 slot) public {
        vm.assume(slot == 0 || slot > 5);
        _mintRoot(alice, 100, 0);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidSlot.selector, slot));
        tiles.expand{value: PRICE}(1, slot, 101);
    }

    function test_expandRevertsOnTakenSlot() public {
        _mintRoot(alice, 100, 0);
        _expand(alice, 1, 2, 101);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.SlotTaken.selector, 1, uint8(2)));
        tiles.expand{value: PRICE}(1, 2, 102);
        assertEq(tiles.expansionsOf(1), 1);
        assertEq(tiles.tokenOfTile(102), 0);
    }

    function test_expandRevertsOnSlotClosedAtMint() public {
        // Bits 1 and 4 set by the minter: those neighbours are already interior.
        _mintRoot(alice, 100, 0x12);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.SlotTaken.selector, 1, uint8(1)));
        tiles.expand{value: PRICE}(1, 1, 101);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.SlotTaken.selector, 1, uint8(4)));
        tiles.expand{value: PRICE}(1, 4, 101);
        _expand(alice, 1, 2, 101);
        _expand(alice, 1, 3, 102);
        _expand(alice, 1, 5, 103);
        assertEq(_mask(1), 0x3e);
        assertEq(tiles.expansionsOf(1), 3);
    }

    function test_fiveExpansionsThenLimit() public {
        _mintRoot(alice, 100, 0);
        for (uint8 slot = 1; slot <= 5; ++slot) {
            _expand(alice, 1, slot, 100 + slot);
        }
        assertEq(_mask(1), 0x3e, "slots 1..5 set, bundled bit untouched");
        assertEq(Bits.popcount(_mask(1)), 5);
        assertEq(tiles.expansionsOf(1), 5);
        assertEq(tiles.totalSupply(), 6);

        // A sixth expansion is refused whatever slot is named.
        for (uint8 slot = 1; slot <= 5; ++slot) {
            vm.prank(alice);
            vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.ExpansionLimitReached.selector, 1));
            tiles.expand{value: PRICE}(1, slot, 200 + slot);
        }
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidSlot.selector, uint8(0)));
        tiles.expand{value: PRICE}(1, 0, 200);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidSlot.selector, uint8(6)));
        tiles.expand{value: PRICE}(1, 6, 200);
        assertEq(tiles.totalSupply(), 6);
        assertEq(address(tiles).balance, 0);
    }

    function test_fullBundledTileHasPopcountSixAndNoFreeSlot() public {
        // Only a child grown by `expand` carries the bundled bit; five expansions of its own fill the mask.
        _mintRoot(alice, 100, 0);
        uint256 child = _expand(alice, 1, 1, 200);
        for (uint8 slot = 1; slot <= 5; ++slot) {
            _expand(alice, child, slot, 200 + slot);
        }
        assertEq(_mask(child), 0x3f);
        assertEq(Bits.popcount(_mask(child)), 6);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.ExpansionLimitReached.selector, child));
        tiles.expand{value: PRICE}(child, 1, 300);
    }

    function test_childrenCanBeExpandedInTurn() public {
        _mintRoot(alice, 100, 0);
        uint256 child = _expand(alice, 1, 1, 101);
        uint256 grandchild = _expand(alice, child, 5, 102);
        (, uint256 parentId, uint8 mask6) = tiles.tile(grandchild);
        assertEq(parentId, child);
        assertEq(mask6, 0x01);
        assertEq(_mask(child), 0x21);
        assertEq(tiles.childAt(child, 5), grandchild);
    }

    function testFuzz_expandKeepsMaskWithinSixBits(uint8 initialMask, uint8[12] calldata slots) public {
        initialMask = uint8(bound(initialMask, 0, 0x3f)) & 0x3e;
        _mintRoot(alice, 0, initialMask);
        uint256 done;
        for (uint256 i = 0; i < slots.length; ++i) {
            uint8 slot = slots[i] % 8;
            uint8 mask = _mask(1);
            vm.prank(alice);
            if (slot == 0 || slot > 5) {
                vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidSlot.selector, slot));
            } else if (done == 5) {
                vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.ExpansionLimitReached.selector, 1));
            } else if (mask & (uint8(1) << slot) != 0) {
                vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.SlotTaken.selector, 1, slot));
            } else {
                ++done;
            }
            tiles.expand{value: PRICE}(1, slot, uint64(1000 + i));
            mask = _mask(1);
            assertLe(mask, 0x3f);
            assertLe(Bits.popcount(mask), 6);
            assertEq(mask & 1, initialMask & 1, "expand never touches the bundled bit");
            assertEq(tiles.expansionsOf(1), done);
            assertLe(done, 5);
            assertEq(address(tiles).balance, 0);
        }
        assertEq(tiles.totalSupply(), 1 + done);
    }

    // ------------------------------------------------------------------ (b) payment and zero balance

    function test_mintAndExpandRequireExactPrice() public {
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.WrongPayment.selector, 0, PRICE));
        tiles.mint(alice, 1, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.WrongPayment.selector, PRICE - 1, PRICE));
        tiles.mint{value: PRICE - 1}(alice, 1, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.WrongPayment.selector, PRICE + 1, PRICE));
        tiles.mint{value: PRICE + 1}(alice, 1, 0, 0);
        tiles.mint{value: PRICE}(alice, 1, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.WrongPayment.selector, 0, PRICE));
        tiles.expand(1, 1, 2);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.WrongPayment.selector, PRICE - 1, PRICE));
        tiles.expand{value: PRICE - 1}(1, 1, 2);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.WrongPayment.selector, 2 * PRICE, PRICE));
        tiles.expand{value: 2 * PRICE}(1, 1, 2);
        vm.stopPrank();
        assertEq(address(tiles).balance, 0);
        assertEq(tiles.totalSupply(), 1);
    }

    function testFuzz_wrongValueAlwaysReverts(uint256 value, bool viaExpand) public {
        vm.assume(value != PRICE);
        _mintRoot(alice, 1, 0);
        vm.deal(alice, value);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.WrongPayment.selector, value, PRICE));
        if (viaExpand) tiles.expand{value: value}(1, 1, 2);
        else tiles.mint{value: value}(alice, 2, 0, 0);
        assertEq(address(tiles).balance, 0);
    }

    function testFuzz_anyConstructorPriceIsForwardedExactly(uint96 price) public {
        EinTileBaseV2 priced = new EinTileBaseV2(SAFE, SAFE, price);
        vm.deal(bob, uint256(price) * 2);
        uint256 safeBefore = SAFE.balance;
        vm.startPrank(bob);
        priced.mint{value: price}(bob, 1, 0, 0);
        priced.expand{value: price}(1, 1, 2);
        vm.stopPrank();
        assertEq(address(priced).balance, 0);
        assertEq(SAFE.balance - safeBefore, uint256(price) * 2);
        assertEq(bob.balance, 0);
    }

    function test_receiveAndFallbackRevert() public {
        vm.startPrank(alice);
        (bool ok, bytes memory ret) = address(tiles).call{value: 1 ether}("");
        assertFalse(ok);
        assertEq(bytes4(ret), EinNonCustodial721.DirectEthRejected.selector);
        (ok, ret) = address(tiles).call("");
        assertFalse(ok);
        assertEq(bytes4(ret), EinNonCustodial721.DirectEthRejected.selector);
        (ok, ret) = address(tiles).call{value: 1 ether}(hex"deadbeef");
        assertFalse(ok);
        assertEq(bytes4(ret), EinNonCustodial721.DirectEthRejected.selector);
        (ok, ret) = address(tiles).call(abi.encodeWithSignature("sweep(address)", alice));
        assertFalse(ok);
        assertEq(bytes4(ret), EinNonCustodial721.DirectEthRejected.selector);
        assertFalse(payable(address(tiles)).send(1));
        vm.stopPrank();
        assertEq(address(tiles).balance, 0);
    }

    function testFuzz_directEthIsAlwaysRefused(uint96 value, bytes4 selector) public {
        vm.assume(selector != IEinTileBaseV2.mint.selector && selector != IEinTileBaseV2.expand.selector);
        vm.deal(alice, value);
        vm.prank(alice);
        (bool ok,) = address(tiles).call{value: value}(abi.encodePacked(selector));
        if (value > 0) assertFalse(ok, "accepted ETH outside mint and expand");
        assertEq(address(tiles).balance, 0);
        assertEq(alice.balance, value);
    }

    function test_mintAndExpandRevertWhenTreasuryRefusesPayment() public {
        RejectingTreasury closed = new RejectingTreasury();
        EinTileBaseV2 blocked = new EinTileBaseV2(SAFE, address(closed), PRICE);
        vm.prank(alice);
        vm.expectRevert(EinNonCustodial721.TreasuryForwardFailed.selector);
        blocked.mint{value: PRICE}(alice, 1, 0, 0);
        assertEq(blocked.totalSupply(), 0);
        assertEq(blocked.tokenOfTile(1), 0);
        assertEq(address(blocked).balance, 0);
    }

    function test_forcedEthIsFlushedToTreasuryByNextMintOrExpand() public {
        vm.deal(address(tiles), 1 ether);
        uint256 safeBefore = SAFE.balance;
        _mintRoot(alice, 1, 0);
        assertEq(address(tiles).balance, 0);
        assertEq(SAFE.balance - safeBefore, 1 ether + PRICE);

        vm.deal(address(tiles), 7 wei);
        _expand(alice, 1, 1, 2);
        assertEq(address(tiles).balance, 0);
        assertEq(SAFE.balance - safeBefore, 1 ether + 7 wei + 2 * PRICE);
    }

    function test_balanceIsZeroWhenRecipientForcesEthInDuringMintAndExpand() public {
        FeedingReceiver feeder = new FeedingReceiver();
        vm.deal(address(feeder), 1 ether);
        uint256 safeBefore = SAFE.balance;

        // The payment leaves before the hook, and what the hook forces in leaves after it.
        vm.expectEmit(true, true, true, true, address(tiles));
        emit EinNonCustodial721.TreasuryForwarded(alice, SAFE, PRICE);
        vm.expectEmit(true, true, true, true, address(tiles));
        emit EinNonCustodial721.TreasuryForwarded(alice, SAFE, 1);
        vm.prank(alice);
        tiles.mint{value: PRICE}(address(feeder), 7, 0, 0);
        assertEq(feeder.fed(), 1);
        assertEq(address(tiles).balance, 0, "tiles hold ETH after a mint");

        vm.prank(address(feeder));
        tiles.expand{value: PRICE}(1, 1, 8);
        assertEq(feeder.fed(), 2);
        assertEq(tiles.ownerOf(2), address(feeder));
        assertEq(address(tiles).balance, 0, "tiles hold ETH after an expansion");
        assertEq(SAFE.balance - safeBefore, 2 * PRICE + 2);
    }

    function test_mintAndExpandRevertWhenTreasuryForcesEthBack() public {
        FeedingTreasury sly = new FeedingTreasury();
        EinTileBaseV2 fed = new EinTileBaseV2(SAFE, address(sly), PRICE);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.EthLeftBehind.selector, 1));
        fed.mint{value: PRICE}(alice, 1, 0, 0);
        // The call is undone as a whole. (Balances are not compared here: `vm.deal`, the stand-in for the forced
        // transfer, is not rolled back with the call the way a real transfer is.)
        assertEq(fed.totalSupply(), 0);
        assertEq(fed.tokenOfTile(1), 0);
        assertEq(alice.balance, 100 ether);
    }

    function test_treasuryCannotReenterWhileBeingPaid() public {
        ReenteringTreasury treasury = new ReenteringTreasury();
        EinTileBaseV2 guarded = new EinTileBaseV2(SAFE, address(treasury), PRICE);
        treasury.arm(guarded);
        vm.prank(alice);
        guarded.mint{value: PRICE}(alice, 1, 0, 0);
        assertTrue(treasury.attempted());
        assertFalse(treasury.reentrySucceeded());
        assertEq(guarded.totalSupply(), 1);
        assertEq(guarded.tokenOfTile(999), 0);
        assertEq(address(guarded).balance, 0);
        assertEq(address(treasury).balance, PRICE);
    }

    function test_holderCannotReenterFromReceiveHook() public {
        ReenteringTileHolder holder = new ReenteringTileHolder(tiles, PRICE);
        vm.deal(address(holder), 1 ether);
        vm.prank(alice);
        tiles.mint{value: PRICE}(address(holder), 1, 0, 0);

        holder.setReenter(true);
        holder.doExpand(1, 2, 50);
        assertEq(holder.blockedCalls(), 2, "both re-entrant calls must be blocked");
        assertEq(tiles.totalSupply(), 2);
        assertEq(_mask(1), 0x04);
        assertEq(tiles.tokenOfTile(4242), 0);
        assertEq(tiles.tokenOfTile(4243), 0);
        assertEq(address(tiles).balance, 0);
        assertEq(address(holder).balance, 1 ether - PRICE);
    }

    function test_mintToContractRequiresReceiver() public {
        NotAReceiver bad = new NotAReceiver();
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(bad)));
        tiles.mint{value: PRICE}(address(bad), 1, 0, 0);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(0)));
        tiles.mint{value: PRICE}(address(0), 1, 0, 0);
        assertEq(tiles.tokenOfTile(1), 0);

        GoodReceiver good = new GoodReceiver();
        vm.prank(alice);
        tiles.mint{value: PRICE}(address(good), 1, 0, 0);
        assertEq(good.received(), 1);
    }

    // ------------------------------------------------------------------ ERC-6551 account

    function test_registryFixtureMatchesLiveSepoliaAnswer() public view {
        // eth_call against the live registry on Sepolia returned this address for these arguments.
        address live = IERC6551Registry(REGISTRY)
            .account(
                0x1111111111111111111111111111111111111111,
                bytes32(0),
                11_155_111,
                0x2222222222222222222222222222222222222222,
                7
            );
        assertEq(live, 0xA09AD204C5aE9BFd42AFaf247a6Ecf5f232cA2d5);
    }

    function test_accountRevertsUntilImplementationIsSet() public {
        vm.expectRevert(EinTileBaseV2.AccountImplementationNotSet.selector);
        tiles.account(1);
    }

    function test_setAccountImplementationOnceByOwnerOnly() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        tiles.setAccountImplementation(address(accountImpl));

        vm.startPrank(SAFE);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.AccountImplementationHasNoCode.selector, address(0)));
        tiles.setAccountImplementation(address(0));
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.AccountImplementationHasNoCode.selector, bob));
        tiles.setAccountImplementation(bob);

        vm.expectEmit(true, true, true, true, address(tiles));
        emit EinTileBaseV2.AccountImplementationSet(address(accountImpl));
        tiles.setAccountImplementation(address(accountImpl));
        assertEq(tiles.accountImplementation(), address(accountImpl));

        MockAccountImplementation second = new MockAccountImplementation();
        vm.expectRevert(EinTileBaseV2.AccountImplementationAlreadySet.selector);
        tiles.setAccountImplementation(address(second));
        vm.expectRevert(EinTileBaseV2.AccountImplementationAlreadySet.selector);
        tiles.setAccountImplementation(address(accountImpl));
        vm.stopPrank();
        assertEq(tiles.accountImplementation(), address(accountImpl));
    }

    function test_accountMatchesCanonicalRegistryAndCreation() public {
        vm.chainId(11_155_111);
        vm.prank(SAFE);
        tiles.setAccountImplementation(address(accountImpl));
        _mintRoot(alice, 9, 0);

        address predicted = tiles.account(1);
        assertEq(
            predicted,
            IERC6551Registry(REGISTRY).account(address(accountImpl), bytes32(0), 11_155_111, address(tiles), 1)
        );
        assertEq(predicted.code.length, 0);
        // Anyone can create it through the registry, and it lands exactly there.
        vm.prank(bob);
        address created =
            IERC6551Registry(REGISTRY).createAccount(address(accountImpl), bytes32(0), 11_155_111, address(tiles), 1);
        assertEq(created, predicted);
        assertGt(predicted.code.length, 0);
        assertEq(MockAccountImplementation(predicted).ping(), 6551);
    }

    function testFuzz_accountMatchesCanonicalRegistry(uint256 tokenId, uint64 chainId) public {
        chainId = uint64(bound(chainId, 1, type(uint64).max - 1));
        vm.chainId(chainId);
        vm.prank(SAFE);
        tiles.setAccountImplementation(address(accountImpl));
        assertEq(
            tiles.account(tokenId),
            IERC6551Registry(REGISTRY).account(address(accountImpl), bytes32(0), chainId, address(tiles), tokenId)
        );
    }

    function test_accountsDifferPerTokenAndPerCollection() public {
        EinTileBaseV2 other = new EinTileBaseV2(SAFE, SAFE, PRICE);
        vm.startPrank(SAFE);
        tiles.setAccountImplementation(address(accountImpl));
        other.setAccountImplementation(address(accountImpl));
        vm.stopPrank();
        assertTrue(tiles.account(1) != tiles.account(2));
        assertTrue(tiles.account(1) != other.account(1));
        assertEq(tiles.account(1), tiles.account(1));
    }

    // ------------------------------------------------------------------ (f) royalty

    function test_royaltyIsTwoPercentToTreasury() public view {
        (address receiver, uint256 amount) = tiles.royaltyInfo(1, 1 ether);
        assertEq(receiver, SAFE);
        assertEq(amount, 0.02 ether);
        (receiver, amount) = tiles.royaltyInfo(1, type(uint256).max);
        assertEq(receiver, SAFE);
        assertEq(amount, type(uint256).max / 50);
    }

    function testFuzz_royaltyIsExactAndOverflowFree(uint256 tokenId, uint256 salePrice) public view {
        (address receiver, uint256 amount) = tiles.royaltyInfo(tokenId, salePrice);
        assertEq(receiver, SAFE);
        assertEq(amount, salePrice / 50);
        assertLe(amount, salePrice);
    }

    // ------------------------------------------------------------------ ownership and flags

    function test_ownershipIsTwoStepAndCannotBeRenounced() public {
        vm.prank(SAFE);
        vm.expectRevert(EinNonCustodial721.RenounceDisabled.selector);
        tiles.renounceOwnership();

        vm.prank(SAFE);
        tiles.transferOwnership(bob);
        assertEq(tiles.owner(), SAFE);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, bob));
        tiles.setAccountImplementation(address(accountImpl));
        vm.prank(bob);
        tiles.acceptOwnership();
        assertEq(tiles.owner(), bob);
        vm.prank(bob);
        tiles.setAccountImplementation(address(accountImpl));
        assertEq(tiles.treasury(), SAFE);
    }

    function test_ownerHasNoPowerOverTilesOrFunds() public {
        _mintRoot(alice, 1, 0);
        vm.startPrank(SAFE);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, SAFE, 1));
        tiles.transferFrom(alice, SAFE, 1);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, SAFE, 1));
        tiles.setFlags(1, true, true);
        vm.stopPrank();
    }

    function test_flagsDefaultFalseHolderOnlyAndClearOnTransfer() public {
        _mintRoot(alice, 1, 0);
        (bool consent, bool governance) = tiles.flagsOf(1);
        assertFalse(consent);
        assertFalse(governance);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, bob, 1));
        tiles.setFlags(1, true, true);
        vm.prank(alice);
        tiles.setFlags(1, true, true);
        (consent, governance) = tiles.flagsOf(1);
        assertTrue(consent);
        assertTrue(governance);

        // Expanding does not move the parent, so its flags stay; the new child starts clean.
        _expand(alice, 1, 1, 2);
        (consent, governance) = tiles.flagsOf(1);
        assertTrue(consent);
        (consent, governance) = tiles.flagsOf(2);
        assertFalse(consent);
        assertFalse(governance);

        vm.prank(alice);
        tiles.transferFrom(alice, bob, 1);
        (consent, governance) = tiles.flagsOf(1);
        assertFalse(consent);
        assertFalse(governance);
    }

    function test_tileDataSurvivesTransfer() public {
        _mintRoot(alice, 55, 0x04);
        _expand(alice, 1, 1, 56);
        vm.prank(alice);
        tiles.safeTransferFrom(alice, bob, 1);
        (uint64 tileId18, uint256 parentId, uint8 mask6) = tiles.tile(1);
        assertEq(tileId18, 55);
        assertEq(parentId, 0);
        assertEq(mask6, 0x06);
        assertEq(tiles.tokenOfTile(55), 1);
        assertEq(tiles.childAt(1, 1), 2);
        assertEq(tiles.ownerOf(2), alice, "the child stays with whoever grew it");
    }

    function test_viewsRevertForUnmintedToken() public {
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 3));
        tiles.tile(3);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 3));
        tiles.expansionsOf(3);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 3));
        tiles.flagsOf(3);
        assertEq(tiles.tokenOfTile(3), 0);
        assertEq(tiles.childAt(3, 1), 0);
    }
}
