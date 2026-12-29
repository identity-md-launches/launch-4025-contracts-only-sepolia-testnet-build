// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {EinNonCustodial721} from "../../src/EinNonCustodial721.sol";
import {EinTileBaseV2} from "../../src/EinTileBaseV2.sol";
import {Bits, FeedingReceiver} from "../utils/Helpers.sol";

/// @notice Drives the tile contract through random mint, expand and transfer sequences. Every call that must fail
/// is expected to revert with its exact error; every call that must succeed is recorded for the invariants.
contract TileHandler is Test {
    uint64 internal constant MAX_TILES = 732_433_546_689_075;

    EinTileBaseV2 public immutable tiles;
    address public immutable safe;
    uint256 public immutable price;
    uint256 public immutable safeStart;
    /// An actor that forces 1 wei into the contract from its ERC-721 hook each time it receives a tile.
    FeedingReceiver public immutable feeder;

    address[] internal actors;
    uint256 public count;
    mapping(uint256 id => uint64 tileId18) public tileGhost;
    mapping(uint256 id => uint256 parentId) public parentGhost;
    mapping(uint256 id => uint8 mask6) public maskGhost;
    mapping(uint256 id => uint8 n) public expansionsGhost;
    mapping(uint256 id => mapping(uint8 slot => uint256 childId)) public childGhost;
    uint256 public forced;
    uint256 public expansions;
    uint256 public limitHits;
    uint256 public takenHits;

    constructor(EinTileBaseV2 tiles_) {
        tiles = tiles_;
        safe = tiles_.treasury();
        price = tiles_.mintPrice();
        safeStart = safe.balance;
        for (uint256 i = 0; i < 4; ++i) {
            actors.push(makeAddr(string.concat("tile-actor-", vm.toString(i))));
        }
        feeder = new FeedingReceiver();
        actors.push(address(feeder));
    }

    function actorCount() external view returns (uint256) {
        return actors.length;
    }

    function actorAt(uint256 i) external view returns (address) {
        return actors[i];
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function _tile(uint64 seed) internal pure returns (uint64) {
        // A crowded corner so collisions happen, the last tile now and then, the whole grid otherwise.
        if (seed % 3 == 0) return uint64(bound(seed, 0, 30));
        if (seed % 11 == 1) return MAX_TILES - 1;
        return uint64(bound(seed, 0, MAX_TILES - 1));
    }

    function _force(uint64 forcedWei) internal {
        if (forcedWei % 4 == 0 && forcedWei != 0) {
            vm.deal(address(tiles), forcedWei);
            forced += forcedWei;
        }
    }

    function _record(uint64 tileId18, uint256 parentId, uint8 mask6) internal returns (uint256 id) {
        id = ++count;
        tileGhost[id] = tileId18;
        parentGhost[id] = parentId;
        maskGhost[id] = mask6;
    }

    function mintRoot(uint256 seed, uint64 tileSeed, uint8 mask6, uint64 forcedWei) external {
        _mint(_actor(seed), tileSeed, 0, mask6, forcedWei);
    }

    /// Only the parent's current holder can link a new tile to it.
    function mintWithParent(uint64 tileSeed, uint256 parentSeed, uint8 mask6) external {
        if (count == 0) return;
        uint256 parentId = bound(parentSeed, 1, count);
        _mint(tiles.ownerOf(parentId), tileSeed, parentId, mask6, 0);
    }

    function mintWithParentByStranger(uint256 seed, uint64 tileSeed, uint256 parentSeed, uint8 mask6) external {
        if (count == 0) return;
        uint256 parentId = bound(parentSeed, 1, count);
        address actor = _actor(seed);
        if (actor == tiles.ownerOf(parentId)) actor = safe;
        vm.deal(actor, actor.balance + price);
        vm.prank(actor);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, actor, parentId));
        tiles.mint{value: price}(actor, _tile(tileSeed), parentId, uint8(bound(mask6, 0, 0x3f)) & 0x3e);
        if (actor == safe) {
            // Keep the treasury's books exact: the refused call returned the value it was given.
            vm.deal(actor, actor.balance - price);
        }
    }

    /// Bit 0 is refused by `mint` for every caller, with or without a parent of their own.
    function mintBundled(uint256 seed, uint64 tileSeed, uint256 parentSeed, uint8 mask6) external {
        uint256 parentId = count == 0 || parentSeed % 2 == 0 ? 0 : bound(parentSeed, 1, count);
        address actor = parentId == 0 ? _actor(seed) : tiles.ownerOf(parentId);
        vm.deal(actor, price);
        vm.prank(actor);
        vm.expectRevert(EinTileBaseV2.BundledBitReserved.selector);
        tiles.mint{value: price}(actor, _tile(tileSeed), parentId, uint8(bound(mask6, 0, 0x3f)) | 0x01);
    }

    function _mint(address actor, uint64 tileSeed, uint256 parentId, uint8 mask6, uint64 forcedWei) internal {
        uint64 tileId18 = _tile(tileSeed);
        mask6 = uint8(bound(mask6, 0, 0x3f)) & 0x3e;
        vm.deal(actor, price);
        if (tiles.tokenOfTile(tileId18) != 0) {
            vm.prank(actor);
            vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOccupied.selector, tileId18));
            tiles.mint{value: price}(actor, tileId18, parentId, mask6);
            return;
        }
        _force(forcedWei);
        vm.prank(actor);
        tiles.mint{value: price}(actor, tileId18, parentId, mask6);
        assertEq(address(tiles).balance, 0, "balance after mint");
        _record(tileId18, parentId, mask6);
    }

    function mintMissingParent(uint256 seed, uint64 tileSeed, uint256 parentSeed) external {
        address actor = _actor(seed);
        uint256 parentId = bound(parentSeed, count + 1, type(uint256).max);
        vm.deal(actor, price);
        vm.prank(actor);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, parentId));
        tiles.mint{value: price}(actor, _tile(tileSeed), parentId, 0);
    }

    function mintOutOfRange(uint256 seed, uint64 tileSeed, uint8 mask6) external {
        address actor = _actor(seed);
        uint64 tileId18 = uint64(bound(tileSeed, MAX_TILES, type(uint64).max));
        vm.deal(actor, price);
        vm.prank(actor);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOutOfRange.selector, tileId18));
        tiles.mint{value: price}(actor, tileId18, 0, uint8(bound(mask6, 0, 0x3f)) & 0x3e);
    }

    function mintBadMask(uint256 seed, uint64 tileSeed, uint8 mask6) external {
        address actor = _actor(seed);
        mask6 = uint8(bound(mask6, 0x40, 0xff));
        vm.deal(actor, price);
        vm.prank(actor);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidMask.selector, mask6));
        tiles.mint{value: price}(actor, _tile(tileSeed), 0, mask6);
    }

    function expand(uint256 tokenSeed, uint8 slotSeed, uint64 tileSeed, uint64 forcedWei) external {
        if (count == 0) return;
        uint256 id = bound(tokenSeed, 1, count);
        uint8 slot = uint8(bound(slotSeed, 1, 5));
        uint64 child = _tile(tileSeed);
        address holder = tiles.ownerOf(id);
        vm.deal(holder, price);

        if (expansionsGhost[id] >= 5) {
            ++limitHits;
            vm.prank(holder);
            vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.ExpansionLimitReached.selector, id));
            tiles.expand{value: price}(id, slot, child);
            return;
        }
        if (maskGhost[id] & (uint8(1) << slot) != 0) {
            ++takenHits;
            vm.prank(holder);
            vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.SlotTaken.selector, id, slot));
            tiles.expand{value: price}(id, slot, child);
            return;
        }
        if (tiles.tokenOfTile(child) != 0) {
            vm.prank(holder);
            vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOccupied.selector, child));
            tiles.expand{value: price}(id, slot, child);
            return;
        }

        _force(forcedWei);
        vm.prank(holder);
        tiles.expand{value: price}(id, slot, child);
        assertEq(address(tiles).balance, 0, "balance after expand");

        uint256 childId = _record(child, id, 0x01);
        maskGhost[id] |= uint8(1) << slot;
        expansionsGhost[id] += 1;
        childGhost[id][slot] = childId;
        ++expansions;
    }

    /// Fills whatever slots a tile has left, so the five-expansion ceiling is reached often.
    function expandAll(uint256 tokenSeed, uint64 tileSeed) external {
        if (count == 0) return;
        uint256 id = bound(tokenSeed, 1, count);
        address holder = tiles.ownerOf(id);
        uint64 child = uint64(bound(tileSeed, 1000, MAX_TILES - 10));
        for (uint8 slot = 1; slot <= 5; ++slot) {
            if (maskGhost[id] & (uint8(1) << slot) != 0) continue;
            while (tiles.tokenOfTile(child) != 0) ++child;
            vm.deal(holder, price);
            vm.prank(holder);
            tiles.expand{value: price}(id, slot, child);
            uint256 childId = _record(child, id, 0x01);
            maskGhost[id] |= uint8(1) << slot;
            expansionsGhost[id] += 1;
            childGhost[id][slot] = childId;
            ++expansions;
        }
    }

    function expandBadSlot(uint256 tokenSeed, uint8 slot, uint64 tileSeed) external {
        if (count == 0) return;
        if (slot >= 1 && slot <= 5) slot = slot % 2 == 0 ? 0 : slot + 5;
        uint256 id = bound(tokenSeed, 1, count);
        address holder = tiles.ownerOf(id);
        vm.deal(holder, price);
        vm.prank(holder);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidSlot.selector, slot));
        tiles.expand{value: price}(id, slot, _tile(tileSeed));
    }

    function expandByStranger(uint256 tokenSeed, uint256 seed, uint8 slotSeed, uint64 tileSeed) external {
        if (count == 0) return;
        uint256 id = bound(tokenSeed, 1, count);
        address actor = _actor(seed);
        if (actor == tiles.ownerOf(id)) actor = safe;
        vm.deal(actor, actor.balance + price);
        vm.prank(actor);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, actor, id));
        tiles.expand{value: price}(id, uint8(bound(slotSeed, 1, 5)), _tile(tileSeed));
        if (actor == safe) {
            // Keep the treasury's books exact: the refused call returned the value it was given.
            vm.deal(actor, actor.balance - price);
        }
    }

    function expandOutOfRange(uint256 tokenSeed, uint8 slotSeed, uint64 tileSeed) external {
        if (count == 0) return;
        uint256 id = bound(tokenSeed, 1, count);
        uint8 slot = uint8(bound(slotSeed, 1, 5));
        if (expansionsGhost[id] >= 5 || maskGhost[id] & (uint8(1) << slot) != 0) return;
        uint64 child = uint64(bound(tileSeed, MAX_TILES, type(uint64).max));
        address holder = tiles.ownerOf(id);
        vm.deal(holder, price);
        vm.prank(holder);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.TileOutOfRange.selector, child));
        tiles.expand{value: price}(id, slot, child);
    }

    function wrongValue(uint256 seed, uint96 value, bool viaExpand) external {
        if (value == price) return;
        address actor = _actor(seed);
        vm.deal(actor, value);
        vm.prank(actor);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.WrongPayment.selector, uint256(value), price));
        if (viaExpand) tiles.expand{value: value}(1, 1, 5);
        else tiles.mint{value: value}(actor, 5, 0, 0);
    }

    function pushEth(uint256 seed, uint96 value, bool withData) external {
        address actor = _actor(seed);
        vm.deal(actor, value);
        vm.prank(actor);
        (bool ok,) = address(tiles).call{value: value}(withData ? bytes(hex"deadbeef") : bytes(""));
        assertFalse(ok, "direct ETH accepted");
    }

    function transfer(uint256 tokenSeed, uint256 toSeed) external {
        if (count == 0) return;
        uint256 id = bound(tokenSeed, 1, count);
        address from = tiles.ownerOf(id);
        vm.prank(from);
        tiles.transferFrom(from, _actor(toSeed), id);
    }
}

contract TileInvariantTest is Test {
    address internal constant SAFE = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 internal constant PRICE = 0.005 ether;
    uint64 internal constant MAX_TILES = 732_433_546_689_075;

    EinTileBaseV2 internal tiles;
    TileHandler internal handler;

    function setUp() public {
        tiles = new EinTileBaseV2(SAFE, SAFE, PRICE);
        handler = new TileHandler(tiles);
        targetContract(address(handler));
        bytes4[] memory selectors = new bytes4[](15);
        selectors[0] = TileHandler.mintRoot.selector;
        selectors[1] = TileHandler.mintWithParent.selector;
        selectors[2] = TileHandler.mintMissingParent.selector;
        selectors[3] = TileHandler.mintOutOfRange.selector;
        selectors[4] = TileHandler.mintBadMask.selector;
        selectors[5] = TileHandler.expand.selector;
        selectors[6] = TileHandler.expandAll.selector;
        selectors[7] = TileHandler.expandBadSlot.selector;
        selectors[8] = TileHandler.expandByStranger.selector;
        selectors[9] = TileHandler.expandOutOfRange.selector;
        selectors[10] = TileHandler.wrongValue.selector;
        selectors[11] = TileHandler.pushEth.selector;
        selectors[12] = TileHandler.transfer.selector;
        selectors[13] = TileHandler.mintWithParentByStranger.selector;
        selectors[14] = TileHandler.mintBundled.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    /// (b) The contract never holds ETH between calls, across every mint and expand sequence.
    function invariant_contractHoldsNoEth() public view {
        assertEq(address(tiles).balance, 0);
    }

    /// (b) Every wei paid for a mint or an expansion, and every wei forced in between or during them, reached the
    /// treasury.
    function invariant_treasuryReceivedEveryWei() public view {
        assertEq(
            SAFE.balance, handler.safeStart() + handler.count() * PRICE + handler.forced() + handler.feeder().fed()
        );
    }

    /// (d) Bit 0 is written by `expand` alone: a tile reads as a bundled child exactly when its parent's holder
    /// grew it into one of the five slots, so no parent has more than five bundled children.
    function invariant_bundledTilesAreExactlyTheExpansionChildren() public view {
        uint256 n = handler.count();
        for (uint256 id = 1; id <= n; ++id) {
            (, uint256 parentId, uint8 mask6) = tiles.tile(id);
            bool grown;
            if (parentId != 0) {
                for (uint8 slot = 1; slot <= 5; ++slot) {
                    if (tiles.childAt(parentId, slot) == id) grown = true;
                }
            }
            assertEq(mask6 & 1 != 0, grown, "bundled bit and expansion record disagree");
        }
    }

    /// (c) Every tile id is below the L=18 bound and belongs to exactly one token.
    function invariant_tileIdsAreBoundedAndUniquelyOccupied() public view {
        uint256 n = handler.count();
        for (uint256 id = 1; id <= n; ++id) {
            (uint64 tileId18, uint256 parentId,) = tiles.tile(id);
            assertLt(tileId18, MAX_TILES);
            assertEq(tileId18, handler.tileGhost(id));
            assertEq(parentId, handler.parentGhost(id));
            assertLt(parentId, id, "a parent is always an older token");
            assertEq(tiles.tokenOfTile(tileId18), id);
        }
    }

    /// (d) Masks stay within six bits, grow only by expansion, and no tile is expanded more than five times.
    function invariant_masksStayWithinSixBitsAndFiveExpansions() public view {
        uint256 n = handler.count();
        for (uint256 id = 1; id <= n; ++id) {
            (,, uint8 mask6) = tiles.tile(id);
            assertLe(mask6, 0x3f);
            assertLe(Bits.popcount(mask6), 6);
            assertEq(mask6, handler.maskGhost(id));
            uint8 expanded = tiles.expansionsOf(id);
            assertLe(expanded, 5);
            assertEq(expanded, handler.expansionsGhost(id));

            uint256 children;
            for (uint8 slot = 0; slot < 8; ++slot) {
                uint256 childId = tiles.childAt(id, slot);
                assertEq(childId, handler.childGhost(id, slot));
                if (childId == 0) continue;
                ++children;
                assertTrue(slot >= 1 && slot <= 5, "child outside slots 1..5");
                assertTrue(mask6 & (uint8(1) << slot) != 0, "child without its slot bit");
                (, uint256 parentId, uint8 childMask) = tiles.tile(childId);
                assertEq(parentId, id);
                assertEq(childMask & 1, 1, "child lost the bundled bit");
            }
            assertEq(children, expanded);
        }
    }

    /// Supply equals the number of successful mints and expansions and can never pass the tile count.
    function invariant_supplyMatchesAndIsCapped() public view {
        assertEq(tiles.totalSupply(), handler.count());
        assertLe(tiles.totalSupply(), MAX_TILES);
        uint256 held;
        for (uint256 i = 0; i < handler.actorCount(); ++i) {
            held += tiles.balanceOf(handler.actorAt(i));
        }
        assertEq(held, handler.count());
    }

    /// (f) Owner, treasury, price and royalty are fixed whatever happens.
    function invariant_configurationNeverChanges() public view {
        assertEq(tiles.owner(), SAFE);
        assertEq(tiles.treasury(), SAFE);
        assertEq(tiles.mintPrice(), PRICE);
        assertEq(tiles.accountImplementation(), address(0));
        (address receiver, uint256 amount) = tiles.royaltyInfo(0, type(uint256).max);
        assertEq(receiver, SAFE);
        assertEq(amount, type(uint256).max / 50);
    }
}
