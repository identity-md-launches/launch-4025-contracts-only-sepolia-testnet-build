// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {EinNonCustodial721} from "../src/EinNonCustodial721.sol";
import {EinPaperProofNFT} from "../src/EinPaperProofNFT.sol";
import {IEinPaperProofNFT} from "../src/interfaces/IEinPaperProofNFT.sol";
import {EinTileBaseV2} from "../src/EinTileBaseV2.sol";

contract BoundaryPropertiesTest is Test {
    address internal constant SAFE = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 internal constant PRICE = 0.005 ether;
    address internal alice;
    address internal bob;
    address internal operator;
    EinPaperProofNFT internal paper;
    EinTileBaseV2 internal tiles;

    function setUp() public {
        alice = makeAddr("boundary-alice");
        bob = makeAddr("boundary-bob");
        operator = makeAddr("boundary-operator");
        vm.deal(alice, 100 ether);
        vm.deal(operator, 100 ether);
        paper = new EinPaperProofNFT(SAFE, SAFE, PRICE);
        tiles = new EinTileBaseV2(SAFE, SAFE, PRICE);
    }

    function _mintPaper(bytes32 merkle, string memory pack) internal returns (uint256 id) {
        id = uint256(keccak256(abi.encodePacked(merkle)));
        IEinPaperProofNFT.Proof memory p = IEinPaperProofNFT.Proof({
            merkle: merkle,
            lean: bytes32(type(uint256).max),
            imdTx: bytes32(0),
            theorems: type(uint32).max,
            axiomClass: type(uint8).max
        });
        vm.prank(alice);
        paper.mint{value: PRICE}(alice, id, p, pack, "");
    }

    function _mintCollection(bool paperCollection) internal returns (EinNonCustodial721 collection, uint256 id) {
        if (paperCollection) {
            id = _mintPaper(bytes32(uint256(1)), "ipfs://pack");
            collection = paper;
        } else {
            vm.prank(alice);
            tiles.mint{value: PRICE}(alice, 0, 0, 0);
            id = 1;
            collection = tiles;
        }
    }

    function test_everyValidMaskPermitsExactlyItsFreeSlots() public {
        uint256 expectedSupply;
        uint64 nextPlace = 64;
        uint256 treasuryBefore = SAFE.balance;
        vm.startPrank(alice);
        for (uint8 initial; initial < 64; ++initial) {
            if (initial & 1 != 0) {
                // Bit 0 is the bundled link, which only `expand` writes.
                vm.expectRevert(EinTileBaseV2.BundledBitReserved.selector);
                tiles.mint{value: PRICE}(alice, initial, 0, initial);
                assertEq(tiles.tokenOfTile(initial), 0);
                continue;
            }
            tiles.mint{value: PRICE}(alice, initial, 0, initial);
            uint256 parent = ++expectedSupply;
            uint8 expectedMask = initial;
            uint8 expanded;
            for (uint8 slot = 1; slot <= 5; ++slot) {
                uint8 bit = uint8(1) << slot;
                if (initial & bit != 0) {
                    vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.SlotTaken.selector, parent, slot));
                    tiles.expand{value: PRICE}(parent, slot, nextPlace);
                    assertEq(tiles.tokenOfTile(nextPlace), 0);
                } else {
                    tiles.expand{value: PRICE}(parent, slot, nextPlace);
                    ++expectedSupply;
                    ++expanded;
                    expectedMask |= bit;
                    assertEq(tiles.childAt(parent, slot), expectedSupply);
                    assertEq(tiles.tokenOfTile(nextPlace), expectedSupply);
                    (uint64 place, uint256 storedParent, uint8 childMask) = tiles.tile(expectedSupply);
                    assertEq(place, nextPlace);
                    assertEq(storedParent, parent);
                    assertEq(childMask, 1);
                    ++nextPlace;
                }
                (,, uint8 storedMask) = tiles.tile(parent);
                assertEq(storedMask, expectedMask);
                assertEq(storedMask & 1, 0, "bundled bit changed");
                assertEq(tiles.expansionsOf(parent), expanded);
                assertEq(address(tiles).balance, 0);
            }
            assertEq(tiles.totalSupply(), expectedSupply);
        }
        vm.stopPrank();
        assertEq(expectedSupply, 112); // 32 roots + 16 clear masks for each of five slots.
        assertEq(SAFE.balance - treasuryBefore, expectedSupply * PRICE);
    }

    function test_everyInvalidMaskAndSlotIsRejectedWithoutReservingATile() public {
        vm.startPrank(alice);
        for (uint256 mask = 64; mask <= 255; ++mask) {
            vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidMask.selector, uint8(mask)));
            tiles.mint{value: PRICE}(alice, 0, 0, uint8(mask));
        }
        tiles.mint{value: PRICE}(alice, 0, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidSlot.selector, uint8(0)));
        tiles.expand{value: PRICE}(1, 0, 1);
        for (uint256 slot = 6; slot <= 255; ++slot) {
            vm.expectRevert(abi.encodeWithSelector(EinTileBaseV2.InvalidSlot.selector, uint8(slot)));
            tiles.expand{value: PRICE}(1, uint8(slot), 1);
        }
        vm.stopPrank();
        assertEq(tiles.tokenOfTile(1), 0);
        assertEq(tiles.expansionsOf(1), 0);
        assertEq(tiles.totalSupply(), 1);
        assertEq(address(tiles).balance, 0);
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_nonCanonicalUint64CalldataCannotWrapToAValidTile(uint192 highBits, bool viaExpand) public {
        highBits = uint192(bound(highBits, 1, type(uint192).max));
        vm.prank(alice);
        tiles.mint{value: PRICE}(alice, 0, 0, 0);
        uint256 dirtyTile = (uint256(highBits) << 64) | 1;
        bytes memory data = viaExpand
            ? bytes.concat(tiles.expand.selector, abi.encode(uint256(1), uint8(1), dirtyTile))
            : bytes.concat(tiles.mint.selector, abi.encode(alice, dirtyTile, uint256(0), uint8(0)));
        uint256 balance = alice.balance;
        vm.prank(alice);
        (bool ok,) = address(tiles).call{value: PRICE}(data);
        assertFalse(ok, "dirty high bits were truncated into a valid tile");
        assertEq(alice.balance, balance);
        assertEq(tiles.tokenOfTile(1), 0);
        assertEq(tiles.expansionsOf(1), 0);
        assertEq(tiles.totalSupply(), 1);
        // The corresponding canonical encoding is valid, so the failure above tested ABI validation.
        vm.prank(alice);
        if (viaExpand) tiles.expand{value: PRICE}(1, 1, 1);
        else tiles.mint{value: PRICE}(alice, 1, 0, 0);
        assertEq(tiles.tokenOfTile(1), 2);
    }

    function test_proofAndMetadataSurviveShortAndLongStorageEncodings() public {
        uint256[9] memory lengths = [uint256(1), 31, 32, 33, 63, 64, 65, 255, 256];
        for (uint256 i; i < lengths.length; ++i) {
            bytes memory pack = new bytes(lengths[i]);
            for (uint256 j; j < pack.length; ++j) {
                pack[j] = bytes1(uint8(65 + j % 26));
            }
            uint256 id = _mintPaper(bytes32(i + 1), string(pack));
            vm.prank(SAFE);
            paper.setCorrectionsURI(id, string(pack));
            vm.prank(alice);
            paper.transferFrom(alice, bob, id);
            IEinPaperProofNFT.Proof memory p = paper.proofOf(id);
            assertEq(p.merkle, bytes32(i + 1));
            assertEq(p.lean, bytes32(type(uint256).max));
            assertEq(p.imdTx, bytes32(0));
            assertEq(p.theorems, type(uint32).max);
            assertEq(p.axiomClass, type(uint8).max);
            assertEq(paper.packURI(id), string(pack));
            assertEq(paper.correctionsURI(id), string(pack));
            vm.prank(SAFE);
            paper.setCorrectionsURI(id, "");
            assertEq(paper.correctionsURI(id), "");
            assertEq(paper.packURI(id), string(pack));
        }
        assertEq(paper.totalSupply(), lengths.length);
    }

    function _assertRoyaltyBounds(EinNonCustodial721 collection, uint256 id, uint256 sale) private view {
        (address recipient, uint256 amount) = collection.royaltyInfo(id, sale);
        assertEq(recipient, SAFE);
        // Quotient/remainder characterization is independent of ERC2981's mulDiv implementation.
        assertLe(amount * 50, sale);
        assertLt(sale - amount * 50, 50);
    }

    function test_royaltyAtRoundingAndIntermediateMultiplicationBoundaries() public view {
        uint256[10] memory sales = [
            uint256(0), 1, 49, 50, 51, 99, 100, type(uint256).max / 200, type(uint256).max / 200 + 1, type(uint256).max
        ];
        for (uint256 i; i < sales.length; ++i) {
            _assertRoyaltyBounds(paper, type(uint256).max, sales[i]);
            _assertRoyaltyBounds(tiles, 0, sales[i]);
        }
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_royaltyIsMonotonicAndHasExactFiftyWeiSteps(uint256 sale, uint256 larger, uint256 id) public view {
        sale = bound(sale, 0, type(uint256).max - 50);
        larger = bound(larger, sale, type(uint256).max);
        EinNonCustodial721[2] memory collections = [EinNonCustodial721(paper), EinNonCustodial721(tiles)];
        for (uint256 i; i < 2; ++i) {
            _assertRoyaltyBounds(collections[i], id, sale);
            _assertRoyaltyBounds(collections[i], id, larger);
            (, uint256 a) = collections[i].royaltyInfo(id, sale);
            (, uint256 b) = collections[i].royaltyInfo(id, larger);
            (, uint256 step) = collections[i].royaltyInfo(id, sale + 50);
            assertGe(b, a);
            assertEq(step, a + 1);
        }
    }

    /// forge-config: default.fuzz.runs = 32
    function testFuzz_failedTransfersRestoreApprovalFlagsAndOwnership(
        bool paperCollection,
        bool safeTransfer,
        bool burn
    ) public {
        (EinNonCustodial721 collection, uint256 id) = _mintCollection(paperCollection);
        vm.startPrank(alice);
        collection.setFlags(id, true, true);
        collection.approve(operator, id);
        vm.stopPrank();
        address caller = burn ? operator : bob;
        address to = burn ? address(0) : bob;
        bytes memory failure = burn
            ? abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(0))
            : abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, bob, id);
        vm.prank(caller);
        vm.expectRevert(failure);
        if (safeTransfer) collection.safeTransferFrom(alice, to, id);
        else collection.transferFrom(alice, to, id);
        assertEq(collection.ownerOf(id), alice);
        assertEq(collection.getApproved(id), operator);
        assertEq(collection.balanceOf(alice), 1);
        assertEq(collection.balanceOf(bob), 0);
        assertEq(collection.totalSupply(), 1);
        (bool consent, bool governance) = collection.flagsOf(id);
        assertTrue(consent && governance);
    }

    /// forge-config: default.fuzz.runs = 32
    function testFuzz_selfTransferClearsApprovalAndFlagsWithoutChangingSupply(bool paperCollection, bool safeTransfer)
        public
    {
        (EinNonCustodial721 collection, uint256 id) = _mintCollection(paperCollection);
        vm.startPrank(alice);
        collection.setFlags(id, true, true);
        collection.approve(operator, id);
        vm.stopPrank();
        vm.prank(operator);
        if (safeTransfer) collection.safeTransferFrom(alice, alice, id);
        else collection.transferFrom(alice, alice, id);
        assertEq(collection.ownerOf(id), alice);
        assertEq(collection.balanceOf(alice), 1);
        assertEq(collection.totalSupply(), 1);
        assertEq(collection.getApproved(id), address(0));
        (bool consent, bool governance) = collection.flagsOf(id);
        assertFalse(consent || governance);
    }

    /// forge-config: default.fuzz.runs = 32
    function testFuzz_transferApprovalDoesNotGrantExpansionAndFlags(bool approveAll) public {
        vm.prank(alice);
        tiles.mint{value: PRICE}(alice, 0, 0, 0);
        vm.prank(alice);
        if (approveAll) tiles.setApprovalForAll(operator, true);
        else tiles.approve(operator, 1);
        vm.startPrank(operator);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, operator, 1));
        tiles.expand{value: PRICE}(1, 1, 1);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, operator, 1));
        tiles.setFlags(1, true, true);
        tiles.transferFrom(alice, bob, 1);
        vm.stopPrank();
        vm.deal(bob, PRICE);
        vm.prank(bob);
        tiles.expand{value: PRICE}(1, 1, 1);
        assertEq(tiles.ownerOf(2), bob);
        assertEq(tiles.expansionsOf(1), 1);
    }
}
