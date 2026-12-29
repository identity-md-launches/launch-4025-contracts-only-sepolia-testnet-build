// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {EinNonCustodial721} from "../src/EinNonCustodial721.sol";
import {EinPaperProofNFT} from "../src/EinPaperProofNFT.sol";
import {IEinPaperProofNFT} from "../src/interfaces/IEinPaperProofNFT.sol";
import {SwitchableTreasury, RecordingNFTReceiver} from "./utils/CallbackFixtures.sol";

/// @dev Owns the collection and receives a mint. From its hook, when the root it is being given is already
/// recorded, it uses the owner's powers to try to change what that root was verified as.
contract OwnerRecipient is IERC721Receiver {
    bytes public verifyResult;
    bytes public revokeResult;
    bool public changed;

    function onERC721Received(address, address, uint256 id, bytes calldata) external returns (bytes4) {
        EinPaperProofNFT paper = EinPaperProofNFT(payable(msg.sender));
        IEinPaperProofNFT.Proof memory p = paper.proofOf(id);
        bool ok;
        (ok, verifyResult) =
            address(paper).call(abi.encodeCall(paper.verifyPaper, (address(this), p, "ipfs://late", "")));
        changed = changed || ok;
        (ok, revokeResult) = address(paper).call(abi.encodeCall(paper.revokePaper, (p.merkle)));
        changed = changed || ok;
        return IERC721Receiver.onERC721Received.selector;
    }
}

/// @notice What an outsider could try against an owner-verified payload, beyond changing one field at a time.
contract VerifiedPayloadTest is Test {
    address internal constant SAFE = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 internal constant PRICE = 0.005 ether;
    bytes32 internal constant ROOT = bytes32(uint256(1));
    uint256 internal constant ID = uint256(keccak256(abi.encodePacked(ROOT)));

    address internal payer;
    SwitchableTreasury internal treasury;
    RecordingNFTReceiver internal receiver;
    EinPaperProofNFT internal paper;

    function setUp() public {
        payer = makeAddr("verified-payload-payer");
        vm.deal(payer, 100 ether);
        treasury = new SwitchableTreasury();
        receiver = new RecordingNFTReceiver();
        paper = new EinPaperProofNFT(SAFE, address(treasury), PRICE);
    }

    function _proof() internal pure returns (IEinPaperProofNFT.Proof memory) {
        return IEinPaperProofNFT.Proof(ROOT, bytes32(uint256(2)), bytes32(uint256(3)), 42, 0);
    }

    /// The two URIs are adjacent in the payload: no other split of the same bytes may pass for the verified one.
    /// forge-config: default.fuzz.runs = 500
    function testFuzz_bytesCannotMoveBetweenPackAndCorrections(uint8 lengthSeed, uint8 cutSeed, uint8 otherSeed)
        public
    {
        uint256 length = bound(lengthSeed, 2, 100);
        uint256 cut = bound(cutSeed, 1, length);
        uint256 other = bound(otherSeed, 1, length - 1);
        if (other >= cut) ++other;
        (string memory pack, string memory errata) = _split(length, cut);
        (string memory otherPack, string memory otherErrata) = _split(length, other);
        bytes32 verified = keccak256(abi.encode(payer, _proof(), pack, errata));

        vm.prank(SAFE);
        paper.verifyPaper(payer, _proof(), pack, errata);
        assertEq(paper.verifiedPayloadOf(ROOT), verified);
        vm.prank(payer);
        vm.expectRevert(
            abi.encodeWithSelector(
                EinPaperProofNFT.PayloadMismatch.selector,
                ROOT,
                keccak256(abi.encode(payer, _proof(), otherPack, otherErrata)),
                verified
            )
        );
        paper.mint{value: PRICE}(payer, ID, _proof(), otherPack, otherErrata);
        vm.prank(payer);
        paper.mint{value: PRICE}(payer, ID, _proof(), pack, errata);
        assertEq(paper.packURI(ID), pack);
        assertEq(paper.correctionsURI(ID), errata);
    }

    /// The same `length` letters, cut in two at `cut`.
    function _split(uint256 length, uint256 cut) internal pure returns (string memory, string memory) {
        bytes memory head = new bytes(cut);
        bytes memory tail = new bytes(length - cut);
        for (uint256 i; i < length; ++i) {
            if (i < cut) head[i] = bytes1(uint8(97 + i % 26));
            else tail[i - cut] = bytes1(uint8(97 + i % 26));
        }
        return (string(head), string(tail));
    }

    /// `theorems` and `axiomClass` are narrower than their ABI words. Set high bits must be refused, not dropped:
    /// otherwise the logged or hashed proof could differ from the stored one.
    /// forge-config: default.fuzz.runs = 500
    function testFuzz_dirtyProofWordsAreRefused(uint256 high, bool axiomField, bool viaVerify) public {
        // Head words: mint(to, id, merkle, lean, imdTx, theorems, axiomClass, ..), verifyPaper(to, merkle, ..).
        bytes memory data = viaVerify
            ? abi.encodeCall(paper.verifyPaper, (payer, _proof(), "ipfs://pack", "ipfs://errata"))
            : abi.encodeCall(paper.mint, (payer, ID, _proof(), "ipfs://pack", "ipfs://errata"));
        uint256 word = (viaVerify ? 4 : 5) + (axiomField ? 1 : 0);
        uint256 width = axiomField ? 8 : 32;
        uint256 dirt = bound(high, 1, type(uint256).max >> width) << width;
        bytes memory dirty = bytes.concat(data);
        assembly ("memory-safe") {
            let slot := add(add(dirty, 36), mul(word, 32))
            mstore(slot, or(mload(slot), dirt))
        }
        address caller = viaVerify ? SAFE : payer;
        uint256 value = viaVerify ? 0 : PRICE;
        vm.prank(caller);
        (bool ok,) = address(paper).call{value: value}(dirty);
        assertFalse(ok, "dirty proof word accepted");
        assertFalse(paper.isMinted(ROOT));
        assertFalse(paper.isVerified(ROOT));
        // Same call without the dirt succeeds, so the refusal was about the dirt.
        vm.prank(caller);
        (ok,) = address(paper).call{value: value}(data);
        assertTrue(ok);
        assertTrue(viaVerify ? paper.isVerified(ROOT) : paper.isMinted(ROOT));
    }

    /// forge-config: default.fuzz.runs = 32
    function testFuzz_failedDeliveryKeepsTheVerification(bool treasuryFails) public {
        vm.prank(SAFE);
        paper.verifyPaper(address(receiver), _proof(), "ipfs://pack", "");
        bytes32 verified = paper.verifiedPayloadOf(ROOT);
        treasury.setRejecting(treasuryFails);
        receiver.setMode(RecordingNFTReceiver.Mode.Reason);
        vm.prank(payer);
        vm.expectRevert(
            treasuryFails
                ? abi.encodeWithSelector(EinNonCustodial721.TreasuryForwardFailed.selector)
                : abi.encodeWithSelector(RecordingNFTReceiver.ReceiverRefused.selector, ID)
        );
        paper.mint{value: PRICE}(address(receiver), ID, _proof(), "ipfs://pack", "");
        assertEq(paper.verifiedPayloadOf(ROOT), verified);
        assertFalse(paper.isMinted(ROOT));

        // The failure did not open the root to another recipient, and the verified mint can be retried.
        treasury.setRejecting(false);
        receiver.setMode(RecordingNFTReceiver.Mode.Accept);
        bytes32 stolen = keccak256(abi.encode(payer, _proof(), "ipfs://pack", ""));
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(EinPaperProofNFT.PayloadMismatch.selector, ROOT, stolen, verified));
        paper.mint{value: PRICE}(payer, ID, _proof(), "ipfs://pack", "");
        vm.prank(payer);
        paper.mint{value: PRICE}(address(receiver), ID, _proof(), "ipfs://pack", "");
        assertEq(paper.ownerOf(ID), address(receiver));
        assertTrue(paper.isVerified(ROOT));
    }

    /// The verified status is final from the moment the root is recorded, even inside the mint itself.
    /// forge-config: default.fuzz.runs = 32
    function testFuzz_ownerCannotRewriteStatusFromInsideTheMint(bool verifiedFirst) public {
        OwnerRecipient owner = new OwnerRecipient();
        EinPaperProofNFT owned = new EinPaperProofNFT(address(owner), address(treasury), PRICE);
        if (verifiedFirst) {
            vm.prank(address(owner));
            owned.verifyPaper(address(owner), _proof(), "ipfs://pack", "");
        }
        bytes32 before = owned.verifiedPayloadOf(ROOT);
        vm.prank(payer);
        owned.mint{value: PRICE}(address(owner), ID, _proof(), "ipfs://pack", "");
        bytes memory minted = abi.encodeWithSelector(EinPaperProofNFT.MerkleAlreadyMinted.selector, ROOT);
        assertFalse(owner.changed());
        assertEq(owner.verifyResult(), minted);
        assertEq(
            owner.revokeResult(),
            verifiedFirst ? minted : abi.encodeWithSelector(EinPaperProofNFT.PaperNotVerified.selector, ROOT)
        );
        assertEq(owned.verifiedPayloadOf(ROOT), before);
        assertEq(owned.isVerified(ROOT), verifiedFirst);
        assertEq(owned.correctionsFromOwner(ID), verifiedFirst);
        assertEq(owned.packURI(ID), "ipfs://pack");
    }
}
