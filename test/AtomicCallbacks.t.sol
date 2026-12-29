// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {EinNonCustodial721} from "../src/EinNonCustodial721.sol";
import {EinPaperProofNFT} from "../src/EinPaperProofNFT.sol";
import {IEinPaperProofNFT} from "../src/interfaces/IEinPaperProofNFT.sol";
import {EinTileBaseV2} from "../src/EinTileBaseV2.sol";
import {SwitchableTreasury, RecordingNFTReceiver, CallbackReentrantProbe} from "./utils/CallbackFixtures.sol";

contract AtomicCallbacksTest is Test {
    address internal constant SAFE = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 internal constant PRICE = 0.005 ether;
    address internal payer;
    SwitchableTreasury internal treasury;
    RecordingNFTReceiver internal receiver;
    EinPaperProofNFT internal paper;
    EinTileBaseV2 internal tiles;

    function setUp() public {
        payer = makeAddr("callback-payer");
        vm.deal(payer, 100 ether);
        treasury = new SwitchableTreasury();
        receiver = new RecordingNFTReceiver();
        paper = new EinPaperProofNFT(SAFE, address(treasury), PRICE);
        tiles = new EinTileBaseV2(SAFE, address(treasury), PRICE);
    }

    function _proof() internal pure returns (IEinPaperProofNFT.Proof memory) {
        return IEinPaperProofNFT.Proof({
            merkle: bytes32(uint256(1)),
            lean: bytes32(type(uint256).max),
            imdTx: bytes32(uint256(2)),
            theorems: type(uint32).max,
            axiomClass: type(uint8).max
        });
    }

    function _id() internal pure returns (uint256) {
        return uint256(keccak256(abi.encodePacked(bytes32(uint256(1)))));
    }

    function _mintPaper(address to) internal {
        vm.prank(payer);
        paper.mint{value: PRICE}(to, _id(), _proof(), "ipfs://immutable", "ipfs://initial-errata");
    }

    function _mintTile(address to) internal {
        vm.prank(payer);
        tiles.mint{value: PRICE}(to, 0, 0, 1);
    }

    function _receiverError(RecordingNFTReceiver.Mode mode, uint256 id) internal view returns (bytes memory) {
        if (mode == RecordingNFTReceiver.Mode.Reason) {
            return abi.encodeWithSelector(RecordingNFTReceiver.ReceiverRefused.selector, id);
        }
        if (mode == RecordingNFTReceiver.Mode.Panic) return abi.encodeWithSignature("Panic(uint256)", 1);
        return abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(receiver));
    }

    function _assertUnmintedPaper() internal {
        assertEq(paper.totalSupply(), 0);
        assertFalse(paper.isMinted(_proof().merkle));
        bytes memory missing = abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, _id());
        vm.expectRevert(missing);
        paper.proofOf(_id());
        vm.expectRevert(missing);
        paper.packURI(_id());
        vm.expectRevert(missing);
        paper.correctionsURI(_id());
        assertEq(paper.balanceOf(address(receiver)), 0);
    }

    function _assertNoPaymentOrCallback(uint256 payerBefore) internal view {
        assertEq(payer.balance, payerBefore, "payer not refunded");
        assertEq(address(treasury).balance, 0, "treasury retained reverted payment");
        assertEq(treasury.received(), 0, "treasury callback state not rolled back");
        assertEq(treasury.payments(), 0);
        assertEq(receiver.calls(), 0);
    }

    /// forge-config: default.fuzz.runs = 64
    function testFuzz_paperReceiverRejectionRollsBackPaymentProofAndUniqueness(uint8 modeSeed) public {
        RecordingNFTReceiver.Mode mode = RecordingNFTReceiver.Mode(bound(modeSeed, 1, 4));
        receiver.setMode(mode);
        uint256 beforeBalance = payer.balance;
        vm.prank(payer);
        vm.expectRevert(_receiverError(mode, _id()));
        paper.mint{value: PRICE}(address(receiver), _id(), _proof(), "ipfs://immutable", "ipfs://initial-errata");
        _assertUnmintedPaper();
        _assertNoPaymentOrCallback(beforeBalance);
        assertEq(address(paper).balance, 0);

        // The rejected root and reentrancy lock must both be reusable.
        receiver.setMode(RecordingNFTReceiver.Mode.Accept);
        _mintPaper(address(receiver));
        assertEq(paper.ownerOf(_id()), address(receiver));
        assertEq(paper.packURI(_id()), "ipfs://immutable");
        assertEq(paper.correctionsURI(_id()), "ipfs://initial-errata");
        assertEq(keccak256(abi.encode(paper.proofOf(_id()))), keccak256(abi.encode(_proof())));
        assertEq(treasury.received(), PRICE);
    }

    /// forge-config: default.fuzz.runs = 64
    function testFuzz_tileReceiverRejectionRollsBackOccupancyAndNextId(uint8 modeSeed) public {
        RecordingNFTReceiver.Mode mode = RecordingNFTReceiver.Mode(bound(modeSeed, 1, 4));
        receiver.setMode(mode);
        uint256 beforeBalance = payer.balance;
        vm.prank(payer);
        vm.expectRevert(_receiverError(mode, 1));
        tiles.mint{value: PRICE}(address(receiver), 0, 0, 1);
        assertEq(tiles.totalSupply(), 0);
        assertEq(tiles.tokenOfTile(0), 0);
        assertEq(tiles.balanceOf(address(receiver)), 0);
        assertEq(address(tiles).balance, 0);
        _assertNoPaymentOrCallback(beforeBalance);

        receiver.setMode(RecordingNFTReceiver.Mode.Accept);
        _mintTile(address(receiver));
        assertEq(tiles.tokenOfTile(0), 1, "failed mint consumed a token id");
        assertEq(tiles.ownerOf(1), address(receiver));
        assertEq(treasury.received(), PRICE);
    }

    /// forge-config: default.fuzz.runs = 64
    function testFuzz_expandReceiverRejectionRestoresParentChildAndPayment(uint8 modeSeed, uint8 slotSeed) public {
        uint8 slot = uint8(bound(slotSeed, 1, 5));
        _mintTile(address(receiver));
        RecordingNFTReceiver.Mode mode = RecordingNFTReceiver.Mode(bound(modeSeed, 1, 4));
        receiver.setMode(mode);
        vm.deal(address(receiver), PRICE);
        bytes memory expandData = abi.encodeCall(tiles.expand, (1, slot, 7));
        vm.expectRevert(_receiverError(mode, 2));
        receiver.execute(address(tiles), PRICE, expandData);
        assertEq(address(receiver).balance, PRICE);
        assertEq(address(treasury).balance, PRICE);
        assertEq(treasury.received(), PRICE);
        assertEq(treasury.payments(), 1);
        assertEq(receiver.calls(), 1);
        assertEq(tiles.totalSupply(), 1);
        assertEq(tiles.balanceOf(address(receiver)), 1);
        assertEq(tiles.expansionsOf(1), 0);
        assertEq(tiles.childAt(1, slot), 0);
        assertEq(tiles.tokenOfTile(7), 0);
        (uint64 place, uint256 parent, uint8 mask) = tiles.tile(1);
        assertEq(place, 0);
        assertEq(parent, 0);
        assertEq(mask, 1, "failed expansion closed the slot");
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 2));
        tiles.tile(2);

        receiver.setMode(RecordingNFTReceiver.Mode.Accept);
        receiver.execute(address(tiles), PRICE, expandData);
        assertEq(tiles.childAt(1, slot), 2);
        assertEq(tiles.tokenOfTile(7), 2);
        assertEq(tiles.expansionsOf(1), 1);
        assertEq(treasury.received(), 2 * PRICE);
        assertEq(address(tiles).balance, 0);
    }

    function test_treasuryRejectionAfterExistingMintRestoresExpansionThenAllowsRetry() public {
        _mintTile(payer);
        treasury.setRejecting(true);
        uint256 balance = payer.balance;
        vm.prank(payer);
        vm.expectRevert(EinNonCustodial721.TreasuryForwardFailed.selector);
        tiles.expand{value: PRICE}(1, 5, 732_433_546_689_074);
        assertEq(payer.balance, balance);
        assertEq(tiles.expansionsOf(1), 0);
        assertEq(tiles.childAt(1, 5), 0);
        assertEq(tiles.tokenOfTile(732_433_546_689_074), 0);
        assertEq(tiles.totalSupply(), 1);
        (,, uint8 mask) = tiles.tile(1);
        assertEq(mask, 1);
        assertEq(treasury.payments(), 1);
        treasury.setRejecting(false);
        vm.prank(payer);
        tiles.expand{value: PRICE}(1, 5, 732_433_546_689_074);
        assertEq(tiles.childAt(1, 5), 2);
        assertEq(tiles.totalSupply(), 2);
        assertEq(treasury.received(), 2 * PRICE);
    }

    function test_treasuryFailureDoesNotReservePaperRootOrCallReceiver() public {
        treasury.setRejecting(true);
        uint256 balance = payer.balance;
        vm.prank(payer);
        vm.expectRevert(EinNonCustodial721.TreasuryForwardFailed.selector);
        paper.mint{value: PRICE}(address(receiver), _id(), _proof(), "ipfs://immutable", "ipfs://initial-errata");
        _assertUnmintedPaper();
        _assertNoPaymentOrCallback(balance);
        treasury.setRejecting(false);
        _mintPaper(address(receiver));
        assertEq(paper.totalSupply(), 1);
        assertEq(receiver.calls(), 1);
    }

    function test_receiverSeesSettledPaymentAndCompleteTokenState() public {
        _mintPaper(address(receiver));
        assertEq(receiver.collectionBalance(), 0);
        assertEq(receiver.supply(), 1);
        assertEq(receiver.holder(), address(receiver));
        assertEq(receiver.operator(), payer);
        assertEq(receiver.from(), address(0));
        assertEq(receiver.tokenId(), _id());
        assertEq(receiver.data(), "");
        assertEq(treasury.received(), PRICE);

        _mintTile(address(receiver));
        vm.deal(address(receiver), PRICE);
        receiver.execute(address(tiles), PRICE, abi.encodeCall(tiles.expand, (1, 3, 1)));
        assertEq(receiver.collectionBalance(), 0);
        assertEq(receiver.supply(), 2);
        assertEq(receiver.holder(), address(receiver));
        assertEq(receiver.operator(), address(receiver));
        assertEq(receiver.tokenId(), 2);
        assertEq(tiles.childAt(1, 3), 2);
        assertEq(treasury.received(), 3 * PRICE);
    }

    function test_zeroPriceSkipsRejectingTreasuryButStillChecksReceiverAndExactPayment() public {
        EinPaperProofNFT freePaper = new EinPaperProofNFT(SAFE, address(treasury), 0);
        EinTileBaseV2 freeTiles = new EinTileBaseV2(SAFE, address(treasury), 0);
        treasury.setRejecting(true);
        freePaper.mint(address(receiver), _id(), _proof(), "ipfs://free", "");
        freeTiles.mint(payer, 0, 0, 0);
        vm.prank(payer);
        freeTiles.expand(1, 1, 1);
        assertEq(freePaper.totalSupply(), 1);
        assertEq(freeTiles.totalSupply(), 2);
        assertEq(treasury.payments(), 0);
        assertEq(receiver.calls(), 1);
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.WrongPayment.selector, 1, 0));
        freeTiles.expand{value: 1}(1, 2, 2);
        receiver.setMode(RecordingNFTReceiver.Mode.WrongSelector);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(receiver)));
        freeTiles.mint(address(receiver), 2, 0, 0);
        assertEq(freeTiles.tokenOfTile(2), 0);
    }

    function test_preexistingForcedEthSurvivesFailedMintAndIsForwardedOnRetry() public {
        vm.deal(address(paper), 7 wei);
        receiver.setMode(RecordingNFTReceiver.Mode.Reason);
        vm.prank(payer);
        vm.expectRevert(_receiverError(RecordingNFTReceiver.Mode.Reason, _id()));
        paper.mint{value: PRICE}(address(receiver), _id(), _proof(), "ipfs://immutable", "");
        assertEq(address(paper).balance, 7 wei, "failed call changed preexisting funds");
        assertEq(treasury.received(), 0);
        receiver.setMode(RecordingNFTReceiver.Mode.Accept);
        _mintPaper(address(receiver));
        assertEq(address(paper).balance, 0);
        assertEq(treasury.received(), PRICE + 7 wei);
    }

    /// forge-config: default.fuzz.runs = 32
    function testFuzz_paperGuardBlocksTreasuryAndReceiverReentry(bool fromTreasury, bool free) public {
        CallbackReentrantProbe probe = new CallbackReentrantProbe();
        uint256 price = free ? 0 : PRICE;
        // A zero-value mint has no treasury callback; test that case at the NFT receiver.
        if (free) fromTreasury = false;
        EinPaperProofNFT target = new EinPaperProofNFT(SAFE, fromTreasury ? address(probe) : SAFE, price);
        IEinPaperProofNFT.Proof memory inner = _proof();
        inner.merkle = bytes32(uint256(2));
        uint256 innerId = uint256(keccak256(abi.encodePacked(inner.merkle)));
        probe.arm(
            address(target),
            abi.encodeCall(target.mint, (address(probe), innerId, inner, "ipfs://nested", "")),
            price,
            false
        );
        vm.deal(address(probe), price);
        vm.prank(payer);
        target.mint{value: price}(fromTreasury ? payer : address(probe), _id(), _proof(), "ipfs://outer", "");
        assertEq(probe.attempts(), 1);
        assertFalse(probe.succeeded());
        assertEq(probe.returned(), abi.encodeWithSelector(ReentrancyGuard.ReentrancyGuardReentrantCall.selector));
        assertEq(target.totalSupply(), 1);
        assertFalse(target.isMinted(inner.merkle));
        assertEq(address(target).balance, 0);
    }

    /// forge-config: default.fuzz.runs = 64
    function testFuzz_tileCrossFunctionReentrancyIsBlocked(bool outerExpand, bool innerExpand, bool treasuryHook)
        public
    {
        CallbackReentrantProbe probe = new CallbackReentrantProbe();
        EinTileBaseV2 target = new EinTileBaseV2(SAFE, treasuryHook ? address(probe) : SAFE, PRICE);
        vm.prank(payer);
        target.mint{value: PRICE}(address(probe), 0, 0, 0);
        bytes memory inner = innerExpand
            ? abi.encodeCall(target.expand, (1, 2, 20))
            : abi.encodeCall(target.mint, (address(probe), 20, 0, 0));
        probe.arm(address(target), inner, PRICE, false);
        vm.deal(address(probe), 3 * PRICE);
        if (outerExpand) {
            probe.execute(address(target), PRICE, abi.encodeCall(target.expand, (1, 1, 10)));
        } else {
            vm.prank(payer);
            target.mint{value: PRICE}(treasuryHook ? payer : address(probe), 10, 0, 0);
        }
        assertEq(probe.attempts(), outerExpand && treasuryHook ? 2 : 1);
        assertFalse(probe.succeeded());
        assertEq(probe.returned(), abi.encodeWithSelector(ReentrancyGuard.ReentrancyGuardReentrantCall.selector));
        assertEq(target.totalSupply(), 2);
        assertEq(target.tokenOfTile(20), 0);
        assertEq(target.childAt(1, 2), 0);
        assertEq(target.expansionsOf(1), outerExpand ? 1 : 0);
        assertEq(address(target).balance, 0);
    }
}
