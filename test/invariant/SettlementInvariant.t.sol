// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {EinNonCustodial721} from "../../src/EinNonCustodial721.sol";
import {EinPaperProofNFT} from "../../src/EinPaperProofNFT.sol";
import {IEinPaperProofNFT} from "../../src/interfaces/IEinPaperProofNFT.sol";
import {EinTileBaseV2} from "../../src/EinTileBaseV2.sol";
import {SwitchableTreasury, RecordingNFTReceiver} from "../utils/CallbackFixtures.sol";

/// @notice Independent ledger for both collections sharing a treasury. Includes failures AFTER state writes.
/// Expected holders, occupancy, and duplicate roots come from inputs and successful calls, never ownerOf/isMinted.
contract SettlementHandler is Test {
    uint256 public constant PRICE = 0.005 ether;
    EinPaperProofNFT public immutable paper;
    EinTileBaseV2 public immutable tiles;
    SwitchableTreasury public immutable treasury;
    RecordingNFTReceiver public immutable receiver;
    address[5] public actors;
    bool public rejectPayment;
    RecordingNFTReceiver.Mode public receiverMode;

    uint256[] public paperIds;
    mapping(bytes32 => bool) public usedMerkle;
    mapping(uint256 => bytes32) public proofHash;
    mapping(uint256 => address) public paperOwner;
    mapping(uint256 => address) public paperApproval;
    mapping(uint256 => bool) public paperFlags;

    struct TileModel {
        uint64 place;
        uint256 parent;
        uint8 mask;
        uint8 expanded;
        address holder;
        address approved;
        bool flags;
    }
    uint256 public tileCount;
    mapping(uint256 => TileModel) public tileModel;
    mapping(uint64 => uint256) public occupied;
    mapping(uint256 => mapping(uint8 => uint256)) public child;
    uint256 public successfulPayments;
    uint256 public successfulCallbacks;
    uint256 public failedOperations;
    uint256 public successfulExpansions;
    uint256 public successfulTransfers;

    constructor(
        EinPaperProofNFT paper_,
        EinTileBaseV2 tiles_,
        SwitchableTreasury treasury_,
        RecordingNFTReceiver receiver_
    ) {
        paper = paper_;
        tiles = tiles_;
        treasury = treasury_;
        receiver = receiver_;
        for (uint256 i; i < 4; ++i) {
            actors[i] = makeAddr(string.concat("settlement-actor-", vm.toString(i)));
        }
        actors[4] = address(receiver_);
    }

    function paperCount() external view returns (uint256) {
        return paperIds.length;
    }

    function setTreasuryFailure(bool reject) external {
        rejectPayment = reject;
        treasury.setRejecting(reject);
    }

    function setReceiverFailure(uint8 seed) external {
        receiverMode = RecordingNFTReceiver.Mode(bound(seed, 0, 4));
        receiver.setMode(receiverMode);
    }

    function _callbackError(address to, uint256 id) private view returns (bytes memory) {
        if (to != address(receiver) || receiverMode == RecordingNFTReceiver.Mode.Accept) return "";
        if (receiverMode == RecordingNFTReceiver.Mode.Reason) {
            return abi.encodeWithSelector(RecordingNFTReceiver.ReceiverRefused.selector, id);
        }
        if (receiverMode == RecordingNFTReceiver.Mode.Panic) return abi.encodeWithSignature("Panic(uint256)", 1);
        return abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, to);
    }

    function _settlementError(address to, uint256 id) private view returns (bytes memory) {
        if (rejectPayment) return abi.encodeWithSelector(EinNonCustodial721.TreasuryForwardFailed.selector);
        return _callbackError(to, id);
    }

    function _paid(address to) private {
        ++successfulPayments;
        if (to == address(receiver)) ++successfulCallbacks;
    }

    function mintPaper(uint256 seed, bytes32 merkle, bytes32 lean, bytes32 auditTx, uint32 theorems, uint8 axiomClass)
        external
    {
        // Alternate a crowded root space with the full bytes32 domain.
        if (seed % 2 == 0) merkle = bytes32(bound(uint256(merkle), 1, 16));
        else if (merkle == bytes32(0)) merkle = bytes32(uint256(1));
        address payer = actors[seed % 4];
        address to = actors[seed % 5];
        uint256 id = uint256(keccak256(abi.encodePacked(merkle)));
        IEinPaperProofNFT.Proof memory proof = IEinPaperProofNFT.Proof(merkle, lean, auditTx, theorems, axiomClass);
        bytes memory failure = usedMerkle[merkle]
            ? abi.encodeWithSelector(EinPaperProofNFT.MerkleAlreadyMinted.selector, merkle)
            : _settlementError(to, id);
        vm.deal(payer, 2 * PRICE);
        vm.prank(payer);
        if (failure.length != 0) vm.expectRevert(failure);
        paper.mint{value: PRICE}(to, id, proof, "ipfs://settlement-pack", "ipfs://initial-corrections");
        assertEq(payer.balance, failure.length == 0 ? PRICE : 2 * PRICE, "paper payer balance");
        if (failure.length != 0) {
            ++failedOperations;
            return;
        }
        usedMerkle[merkle] = true;
        paperIds.push(id);
        paperOwner[id] = to;
        proofHash[id] = keccak256(abi.encode(proof));
        _paid(to);
    }

    function mintTile(uint256 seed, uint64 placeSeed, uint8 maskSeed) external {
        uint64 place = uint64(bound(placeSeed, 0, 63));
        uint8 mask = uint8(bound(maskSeed, 0, 63));
        address payer = actors[seed % 4];
        address to = actors[seed % 5];
        uint256 nextId = tileCount + 1;
        bytes memory failure = occupied[place] != 0
            ? abi.encodeWithSelector(EinTileBaseV2.TileOccupied.selector, place)
            : _settlementError(to, nextId);
        vm.deal(payer, 2 * PRICE);
        vm.prank(payer);
        if (failure.length != 0) vm.expectRevert(failure);
        tiles.mint{value: PRICE}(to, place, 0, mask);
        assertEq(payer.balance, failure.length == 0 ? PRICE : 2 * PRICE, "tile payer balance");
        if (failure.length != 0) {
            ++failedOperations;
            return;
        }
        _recordTile(place, 0, mask, to);
        _paid(to);
    }

    function _recordTile(uint64 place, uint256 parent, uint8 mask, address to) private {
        uint256 id = ++tileCount;
        tileModel[id] = TileModel(place, parent, mask, 0, to, address(0), false);
        occupied[place] = id;
    }

    function expand(uint256 seed, uint8 slotSeed, uint64 placeSeed, bool stranger) external {
        uint256 id = bound(seed, 1, tileCount);
        uint8 slot = uint8(bound(slotSeed, 0, 7));
        uint64 place = uint64(bound(placeSeed, 0, 63));
        TileModel storage parent = tileModel[id];
        address caller = parent.holder;
        if (stranger) caller = caller == actors[0] ? actors[1] : actors[0];
        bytes memory failure;
        if (stranger) {
            failure = abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, caller, id);
        } else if (slot == 0 || slot > 5) {
            failure = abi.encodeWithSelector(EinTileBaseV2.InvalidSlot.selector, slot);
        } else if (parent.expanded == 5) {
            failure = abi.encodeWithSelector(EinTileBaseV2.ExpansionLimitReached.selector, id);
        } else if (parent.mask & (uint8(1) << slot) != 0) {
            failure = abi.encodeWithSelector(EinTileBaseV2.SlotTaken.selector, id, slot);
        } else if (occupied[place] != 0) {
            failure = abi.encodeWithSelector(EinTileBaseV2.TileOccupied.selector, place);
        } else {
            failure = _settlementError(caller, tileCount + 1);
        }
        vm.deal(caller, 2 * PRICE);
        vm.prank(caller);
        if (failure.length != 0) vm.expectRevert(failure);
        tiles.expand{value: PRICE}(id, slot, place);
        assertEq(caller.balance, failure.length == 0 ? PRICE : 2 * PRICE, "expansion payer balance");
        if (failure.length != 0) {
            ++failedOperations;
            return;
        }
        ++parent.expanded;
        parent.mask |= uint8(1) << slot;
        _recordTile(place, id, 1, caller);
        child[id][slot] = tileCount;
        ++successfulExpansions;
        _paid(caller);
    }

    function transferPaper(uint256 seed, uint256 toSeed, bool safeTransfer, bool approved) external {
        uint256 id = paperIds[seed % paperIds.length];
        address from = paperOwner[id];
        address to = actors[toSeed % 5];
        address operator = from == actors[0] ? actors[1] : actors[0];
        vm.prank(from);
        paper.setFlags(id, true, true);
        paperFlags[id] = true;
        if (approved) {
            vm.prank(from);
            paper.approve(operator, id);
            paperApproval[id] = operator;
        }
        bytes memory failure = safeTransfer ? _callbackError(to, id) : bytes("");
        vm.prank(approved ? operator : from);
        if (failure.length != 0) vm.expectRevert(failure);
        if (safeTransfer) paper.safeTransferFrom(from, to, id, hex"ff00");
        else paper.transferFrom(from, to, id);
        if (failure.length != 0) {
            ++failedOperations;
            return;
        }
        paperOwner[id] = to;
        paperApproval[id] = address(0);
        paperFlags[id] = false;
        ++successfulTransfers;
        if (safeTransfer && to == address(receiver)) ++successfulCallbacks;
    }

    function transferTile(uint256 seed, uint256 toSeed, bool safeTransfer, bool approved) external {
        uint256 id = bound(seed, 1, tileCount);
        TileModel storage model = tileModel[id];
        address from = model.holder;
        address to = actors[toSeed % 5];
        address operator = from == actors[0] ? actors[1] : actors[0];
        vm.prank(from);
        tiles.setFlags(id, true, true);
        model.flags = true;
        if (approved) {
            vm.prank(from);
            tiles.approve(operator, id);
            model.approved = operator;
        }
        bytes memory failure = safeTransfer ? _callbackError(to, id) : bytes("");
        vm.prank(approved ? operator : from);
        if (failure.length != 0) vm.expectRevert(failure);
        if (safeTransfer) tiles.safeTransferFrom(from, to, id, hex"ff00");
        else tiles.transferFrom(from, to, id);
        if (failure.length != 0) {
            ++failedOperations;
            return;
        }
        model.holder = to;
        model.approved = address(0);
        model.flags = false;
        ++successfulTransfers;
        if (safeTransfer && to == address(receiver)) ++successfulCallbacks;
    }

    function pushEth(uint256 seed, uint64 value, bool toPaper, bool withData) external {
        address sender = actors[seed % 4];
        vm.deal(sender, value);
        address target = toPaper ? address(paper) : address(tiles);
        vm.prank(sender);
        (bool ok, bytes memory result) = target.call{value: value}(withData ? bytes(hex"11223344") : bytes(""));
        assertFalse(ok, "direct ETH accepted");
        assertEq(result, abi.encodeWithSelector(EinNonCustodial721.DirectEthRejected.selector));
        assertEq(sender.balance, value);
        ++failedOperations;
    }

    function assertSettlement() external view {
        assertEq(address(paper).balance, 0, "paper retained a payment");
        assertEq(address(tiles).balance, 0, "tiles retained a payment");
        assertEq(address(treasury).balance, successfulPayments * PRICE);
        assertEq(treasury.received(), successfulPayments * PRICE);
        assertEq(treasury.payments(), successfulPayments);
        assertEq(receiver.calls(), successfulCallbacks, "reverted callback state persisted");
        assertEq(successfulPayments, paperIds.length + tileCount);
    }

    function assertPaperLedger() external view {
        assertEq(paper.totalSupply(), paperIds.length);
        uint256[5] memory balances;
        for (uint256 i; i < paperIds.length; ++i) {
            uint256 id = paperIds[i];
            assertEq(paper.ownerOf(id), paperOwner[id]);
            assertEq(paper.getApproved(id), paperApproval[id]);
            (bool consent, bool governance) = paper.flagsOf(id);
            assertEq(consent, paperFlags[id]);
            assertEq(governance, paperFlags[id]);
            IEinPaperProofNFT.Proof memory p = paper.proofOf(id);
            assertEq(keccak256(abi.encode(p)), proofHash[id]);
            assertTrue(paper.isMinted(p.merkle));
            assertEq(id, uint256(keccak256(abi.encodePacked(p.merkle))));
            assertEq(paper.packURI(id), "ipfs://settlement-pack");
            assertEq(paper.tokenURI(id), "ipfs://settlement-pack");
            assertEq(paper.correctionsURI(id), "ipfs://initial-corrections");
            for (uint256 a; a < 5; ++a) {
                if (paperOwner[id] == actors[a]) ++balances[a];
            }
        }
        for (uint256 a; a < 5; ++a) {
            assertEq(paper.balanceOf(actors[a]), balances[a]);
        }
    }

    function assertTileLedger() external view {
        assertEq(tiles.totalSupply(), tileCount);
        uint256[5] memory balances;
        for (uint256 id = 1; id <= tileCount; ++id) {
            TileModel storage model = tileModel[id];
            assertEq(tiles.ownerOf(id), model.holder);
            assertEq(tiles.getApproved(id), model.approved);
            (bool consent, bool governance) = tiles.flagsOf(id);
            assertEq(consent, model.flags);
            assertEq(governance, model.flags);
            (uint64 place, uint256 parent, uint8 mask) = tiles.tile(id);
            assertEq(place, model.place);
            assertEq(parent, model.parent);
            assertEq(mask, model.mask);
            assertLe(mask, 63);
            assertEq(tiles.expansionsOf(id), model.expanded);
            assertLe(model.expanded, 5);
            uint256 children;
            for (uint8 slot; slot < 8; ++slot) {
                assertEq(tiles.childAt(id, slot), child[id][slot]);
                if (child[id][slot] != 0) {
                    ++children;
                    TileModel storage descendant = tileModel[child[id][slot]];
                    assertEq(descendant.parent, id);
                    assertEq(descendant.mask & 1, 1);
                    assertTrue(mask & (uint8(1) << slot) != 0);
                }
            }
            assertEq(children, model.expanded);
            for (uint256 a; a < 5; ++a) {
                if (model.holder == actors[a]) ++balances[a];
            }
        }
        // Check the complement too: failed mints must not silently reserve an unused tile.
        for (uint64 place; place < 64; ++place) {
            assertEq(tiles.tokenOfTile(place), occupied[place]);
        }
        for (uint256 a; a < 5; ++a) {
            assertEq(tiles.balanceOf(actors[a]), balances[a]);
        }
    }
}

/// forge-config: default.invariant.runs = 256
/// forge-config: default.invariant.depth = 96
contract SettlementInvariantTest is Test {
    address internal constant SAFE = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    SettlementHandler internal handler;

    function setUp() public {
        SwitchableTreasury treasury = new SwitchableTreasury();
        RecordingNFTReceiver receiver = new RecordingNFTReceiver();
        EinPaperProofNFT paper = new EinPaperProofNFT(SAFE, address(treasury), 0.005 ether);
        EinTileBaseV2 tiles = new EinTileBaseV2(SAFE, address(treasury), 0.005 ether);
        handler = new SettlementHandler(paper, tiles, treasury, receiver);
        // Seed both an EOA holder and a contract holder, so failures/transfers are reachable from call one.
        handler.mintPaper(0, bytes32(uint256(1)), bytes32(uint256(2)), bytes32(uint256(3)), 0, 0);
        handler.mintPaper(
            4, bytes32(uint256(2)), bytes32(uint256(4)), bytes32(uint256(5)), type(uint32).max, type(uint8).max
        );
        handler.mintTile(0, 0, 0);
        handler.mintTile(4, 1, 1);
        targetContract(address(handler));
        bytes4[] memory selectors = new bytes4[](8);
        selectors[0] = SettlementHandler.setTreasuryFailure.selector;
        selectors[1] = SettlementHandler.setReceiverFailure.selector;
        selectors[2] = SettlementHandler.mintPaper.selector;
        selectors[3] = SettlementHandler.mintTile.selector;
        selectors[4] = SettlementHandler.expand.selector;
        selectors[5] = SettlementHandler.transferPaper.selector;
        selectors[6] = SettlementHandler.transferTile.selector;
        selectors[7] = SettlementHandler.pushEth.selector;
        targetSelector(FuzzSelector(address(handler), selectors));
    }

    function invariant_atomicSettlementAndIndependentTokenLedgers() public view {
        handler.assertSettlement();
        handler.assertPaperLedger();
        handler.assertTileLedger();
    }

    function test_handlerReachesFailureRecoveryTransfersAndExpansions() public {
        handler.setTreasuryFailure(true);
        handler.mintPaper(3, bytes32(uint256(9)), bytes32(0), bytes32(0), 1, 0);
        handler.expand(1, 1, 2, false);
        handler.setTreasuryFailure(false);
        handler.setReceiverFailure(2);
        handler.expand(2, 1, 2, false);
        handler.transferPaper(0, 4, true, true);
        invariant_atomicSettlementAndIndependentTokenLedgers();
        handler.setReceiverFailure(0);
        handler.expand(2, 1, 2, false);
        handler.transferPaper(0, 4, true, true);
        handler.transferTile(1, 4, true, false);
        assertEq(handler.failedOperations(), 4);
        assertEq(handler.successfulExpansions(), 1);
        assertEq(handler.successfulTransfers(), 2);
        invariant_atomicSettlementAndIndependentTokenLedgers();
    }
}
