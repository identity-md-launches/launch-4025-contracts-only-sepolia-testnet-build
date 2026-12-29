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
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {EinNonCustodial721} from "../src/EinNonCustodial721.sol";
import {EinPaperProofNFT} from "../src/EinPaperProofNFT.sol";
import {IEinPaperProofNFT} from "../src/interfaces/IEinPaperProofNFT.sol";
import {
    RejectingTreasury,
    GoodReceiver,
    NotAReceiver,
    ReenteringPaperReceiver,
    FeedingReceiver,
    FeedingTreasury
} from "./utils/Helpers.sol";

contract EinPaperProofNFTTest is Test {
    address internal constant SAFE = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 internal constant PRICE = 0.005 ether;
    string internal constant LICENCE = "CC BY-NC 4.0; commercial licensing on application";
    string internal constant PACK = "ipfs://bafybeibjwqntehohgcngtvda5savmsi3pws5bjpdifdeq6k2zocnjvyr3e";
    bytes32 internal constant MERKLE = 0x95c14c29f6497714372e28ad8b472e677919e0fb32d3257cd278a3be4c938c4e;

    EinPaperProofNFT internal paper;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        paper = new EinPaperProofNFT(SAFE, SAFE, PRICE);
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
    }

    // ------------------------------------------------------------------ helpers

    function _proof(bytes32 merkle) internal pure returns (IEinPaperProofNFT.Proof memory) {
        return IEinPaperProofNFT.Proof({
            merkle: merkle,
            lean: keccak256(abi.encode("lean", merkle)),
            imdTx: keccak256(abi.encode("tx", merkle)),
            theorems: 42,
            axiomClass: 0
        });
    }

    function _id(bytes32 merkle) internal pure returns (uint256) {
        return uint256(keccak256(abi.encodePacked(merkle)));
    }

    function _mint(address minter, address to, bytes32 merkle) internal returns (uint256 id) {
        id = _id(merkle);
        vm.prank(minter);
        paper.mint{value: PRICE}(to, id, _proof(merkle), PACK, "");
    }

    /// The owner verifies the one payload that may be minted for `p.merkle`.
    function _verify(address to, IEinPaperProofNFT.Proof memory p, string memory pack, string memory corrections)
        internal
    {
        vm.prank(SAFE);
        paper.verifyPaper(to, p, pack, corrections);
    }

    /// A mint by alice of a payload other than the verified one must fail with the exact mismatch error.
    function _expectMismatchedMint(
        address to,
        IEinPaperProofNFT.Proof memory p,
        string memory pack,
        string memory corrections
    ) internal {
        bytes memory err = abi.encodeWithSelector(
            EinPaperProofNFT.PayloadMismatch.selector,
            p.merkle,
            keccak256(abi.encode(to, p, pack, corrections)),
            paper.verifiedPayloadOf(p.merkle)
        );
        uint256 id = _id(p.merkle);
        vm.prank(alice);
        vm.expectRevert(err);
        paper.mint{value: PRICE}(to, id, p, pack, corrections);
    }

    function _assertProofEq(IEinPaperProofNFT.Proof memory a, IEinPaperProofNFT.Proof memory b) internal pure {
        assertEq(a.merkle, b.merkle, "merkle");
        assertEq(a.lean, b.lean, "lean");
        assertEq(a.imdTx, b.imdTx, "imdTx");
        assertEq(a.theorems, b.theorems, "theorems");
        assertEq(a.axiomClass, b.axiomClass, "axiomClass");
    }

    // ------------------------------------------------------------------ construction and constants

    function test_collectionStartsEmptyWithBriefParameters() public view {
        assertEq(paper.name(), "EIN Paper Proof");
        assertEq(paper.symbol(), "EINP");
        assertEq(paper.totalSupply(), 0);
        assertEq(paper.owner(), SAFE);
        assertEq(paper.pendingOwner(), address(0));
        assertEq(paper.treasury(), SAFE);
        assertEq(paper.mintPrice(), PRICE);
        assertEq(paper.ROYALTY_BPS(), 200);
        assertEq(address(paper).balance, 0);
    }

    function test_licenceIsTheExactString() public view {
        assertEq(paper.licence(), LICENCE);
        assertEq(keccak256(bytes(paper.licence())), keccak256("CC BY-NC 4.0; commercial licensing on application"));
    }

    function test_ownerIsTheArgumentNotTheDeployer() public {
        vm.prank(bob);
        EinPaperProofNFT other = new EinPaperProofNFT(alice, SAFE, PRICE);
        assertEq(other.owner(), alice);
        assertTrue(other.owner() != bob);
    }

    function test_constructorRejectsZeroOwner() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableInvalidOwner.selector, address(0)));
        new EinPaperProofNFT(address(0), SAFE, PRICE);
    }

    function test_constructorRejectsZeroTreasury() public {
        vm.expectRevert(EinNonCustodial721.ZeroTreasury.selector);
        new EinPaperProofNFT(SAFE, address(0), PRICE);
    }

    function test_supportsTheRequestedInterfaces() public view {
        assertTrue(paper.supportsInterface(type(IERC165).interfaceId));
        assertTrue(paper.supportsInterface(type(IERC721).interfaceId));
        assertTrue(paper.supportsInterface(type(IERC721Metadata).interfaceId));
        assertTrue(paper.supportsInterface(type(IERC2981).interfaceId));
        assertTrue(paper.supportsInterface(bytes4(0x49064906)));
        assertFalse(paper.supportsInterface(bytes4(0xffffffff)));
        assertFalse(paper.supportsInterface(bytes4(0x12345678)));
    }

    // ------------------------------------------------------------------ (a) token id and duplicates

    function test_mintStoresProofAndForwardsExactPrice() public {
        uint256 id = _id(MERKLE);
        IEinPaperProofNFT.Proof memory p = _proof(MERKLE);
        uint256 safeBefore = SAFE.balance;
        uint256 aliceBefore = alice.balance;

        vm.expectEmit(true, true, true, true, address(paper));
        emit EinPaperProofNFT.ProofMinted(id, bob, MERKLE, p, PACK);
        vm.expectEmit(true, true, true, true, address(paper));
        emit EinPaperProofNFT.CorrectionsURISet(id, "ipfs://errata-0");
        vm.expectEmit(true, true, true, true, address(paper));
        emit IERC721.Transfer(address(0), bob, id);
        vm.expectEmit(true, true, true, true, address(paper));
        emit EinNonCustodial721.TreasuryForwarded(alice, SAFE, PRICE);
        vm.prank(alice);
        paper.mint{value: PRICE}(bob, id, p, PACK, "ipfs://errata-0");

        assertEq(paper.ownerOf(id), bob);
        assertEq(paper.balanceOf(bob), 1);
        assertEq(paper.totalSupply(), 1);
        _assertProofEq(paper.proofOf(id), p);
        assertEq(paper.packURI(id), PACK);
        assertEq(paper.tokenURI(id), PACK);
        assertEq(paper.correctionsURI(id), "ipfs://errata-0");
        assertTrue(paper.isMinted(MERKLE));
        assertEq(address(paper).balance, 0, "contract kept ETH");
        assertEq(SAFE.balance - safeBefore, PRICE, "treasury not paid exactly");
        assertEq(aliceBefore - alice.balance, PRICE, "minter paid something else");
    }

    function test_tokenIdOfMatchesKeccakOfMerkle() public view {
        assertEq(paper.tokenIdOf(MERKLE), uint256(keccak256(abi.encodePacked(MERKLE))));
        assertEq(paper.tokenIdOf(MERKLE), uint256(keccak256(abi.encode(MERKLE))));
    }

    function test_mintRevertsWhenTokenIdIsNotTheMerkleHash() public {
        uint256 id = _id(MERKLE);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinPaperProofNFT.TokenIdMismatch.selector, id + 1, id));
        paper.mint{value: PRICE}(alice, id + 1, _proof(MERKLE), PACK, "");

        // The raw Merkle root is not the id either.
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinPaperProofNFT.TokenIdMismatch.selector, uint256(MERKLE), id));
        paper.mint{value: PRICE}(alice, uint256(MERKLE), _proof(MERKLE), PACK, "");
        assertEq(paper.totalSupply(), 0);
    }

    function testFuzz_mintRevertsOnAnyOtherTokenId(bytes32 merkle, uint256 tokenId) public {
        vm.assume(merkle != bytes32(0));
        uint256 id = _id(merkle);
        vm.assume(tokenId != id);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinPaperProofNFT.TokenIdMismatch.selector, tokenId, id));
        paper.mint{value: PRICE}(alice, tokenId, _proof(merkle), PACK, "");
    }

    function testFuzz_mintSucceedsOnlyWithDerivedId(
        bytes32 merkle,
        bytes32 lean,
        bytes32 imdTx,
        uint32 theorems,
        uint8 axiomClass,
        string calldata corrections
    ) public {
        vm.assume(merkle != bytes32(0));
        IEinPaperProofNFT.Proof memory p = IEinPaperProofNFT.Proof({
            merkle: merkle, lean: lean, imdTx: imdTx, theorems: theorems, axiomClass: axiomClass
        });
        uint256 id = uint256(keccak256(abi.encodePacked(merkle)));
        uint256 safeBefore = SAFE.balance;
        vm.prank(alice);
        paper.mint{value: PRICE}(bob, id, p, PACK, corrections);
        assertEq(paper.ownerOf(id), bob);
        _assertProofEq(paper.proofOf(id), p);
        assertEq(paper.correctionsURI(id), corrections);
        assertEq(address(paper).balance, 0);
        assertEq(SAFE.balance - safeBefore, PRICE);
    }

    function test_duplicateMerkleReverts() public {
        uint256 id = _mint(alice, alice, MERKLE);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinPaperProofNFT.MerkleAlreadyMinted.selector, MERKLE));
        paper.mint{value: PRICE}(alice, id, _proof(MERKLE), PACK, "");

        // Another minter, another recipient and different companion fields do not make it a new edition.
        IEinPaperProofNFT.Proof memory other = _proof(MERKLE);
        other.lean = bytes32(uint256(1));
        other.theorems = 7;
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(EinPaperProofNFT.MerkleAlreadyMinted.selector, MERKLE));
        paper.mint{value: PRICE}(bob, id, other, "ipfs://other", "ipfs://x");

        assertEq(paper.totalSupply(), 1);
        assertEq(paper.ownerOf(id), alice);
    }

    function test_duplicateMerkleRevertsAfterTransfer() public {
        uint256 id = _mint(alice, alice, MERKLE);
        vm.prank(alice);
        paper.transferFrom(alice, bob, id);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinPaperProofNFT.MerkleAlreadyMinted.selector, MERKLE));
        paper.mint{value: PRICE}(alice, id, _proof(MERKLE), PACK, "");
    }

    function testFuzz_duplicateMerkleReverts(bytes32 merkle, address secondMinter) public {
        vm.assume(merkle != bytes32(0));
        vm.assume(secondMinter != address(0));
        uint256 id = _mint(alice, alice, merkle);
        vm.deal(secondMinter, PRICE);
        vm.prank(secondMinter);
        vm.expectRevert(abi.encodeWithSelector(EinPaperProofNFT.MerkleAlreadyMinted.selector, merkle));
        paper.mint{value: PRICE}(alice, id, _proof(merkle), PACK, "");
    }

    function test_distinctMerklesMintDistinctTokens() public {
        uint256 a = _mint(alice, alice, bytes32(uint256(1)));
        uint256 b = _mint(alice, alice, bytes32(uint256(2)));
        assertTrue(a != b);
        assertEq(paper.totalSupply(), 2);
        assertEq(paper.balanceOf(alice), 2);
    }

    function test_mintRejectsZeroMerkle() public {
        vm.prank(alice);
        vm.expectRevert(EinPaperProofNFT.ZeroMerkle.selector);
        paper.mint{value: PRICE}(alice, _id(bytes32(0)), _proof(bytes32(0)), PACK, "");
        assertFalse(paper.isMinted(bytes32(0)));
    }

    function test_mintRejectsEmptyPackURI() public {
        vm.prank(alice);
        vm.expectRevert(EinPaperProofNFT.EmptyPackURI.selector);
        paper.mint{value: PRICE}(alice, _id(MERKLE), _proof(MERKLE), "", "");
    }

    function test_mintRejectsZeroRecipient() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(0)));
        paper.mint{value: PRICE}(address(0), _id(MERKLE), _proof(MERKLE), PACK, "");
    }

    function test_mintToContractRequiresReceiver() public {
        NotAReceiver bad = new NotAReceiver();
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(bad)));
        paper.mint{value: PRICE}(address(bad), _id(MERKLE), _proof(MERKLE), PACK, "");
        assertEq(address(paper).balance, 0);
        assertEq(paper.totalSupply(), 0);

        GoodReceiver good = new GoodReceiver();
        _mint(alice, address(good), MERKLE);
        assertEq(good.received(), 1);
        assertEq(paper.ownerOf(_id(MERKLE)), address(good));
    }

    function test_viewsRevertForUnmintedToken() public {
        uint256 id = _id(MERKLE);
        bytes memory err = abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, id);
        vm.expectRevert(err);
        paper.proofOf(id);
        vm.expectRevert(err);
        paper.packURI(id);
        vm.expectRevert(err);
        paper.correctionsURI(id);
        vm.expectRevert(err);
        paper.tokenURI(id);
        vm.expectRevert(err);
        paper.flagsOf(id);
        assertFalse(paper.isMinted(MERKLE));
    }

    // ------------------------------------------------------------------ (b) payment and zero balance

    function test_mintRevertsOnUnderpaymentOverpaymentAndNoPayment() public {
        uint256 id = _id(MERKLE);
        IEinPaperProofNFT.Proof memory p = _proof(MERKLE);
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.WrongPayment.selector, PRICE - 1, PRICE));
        paper.mint{value: PRICE - 1}(alice, id, p, PACK, "");
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.WrongPayment.selector, PRICE + 1, PRICE));
        paper.mint{value: PRICE + 1}(alice, id, p, PACK, "");
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.WrongPayment.selector, 0, PRICE));
        paper.mint(alice, id, p, PACK, "");
        vm.stopPrank();
        assertEq(address(paper).balance, 0);
        assertEq(paper.totalSupply(), 0);
    }

    function testFuzz_mintRevertsUnlessValueIsExactlyThePrice(uint256 value) public {
        vm.assume(value != PRICE);
        vm.deal(alice, value);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.WrongPayment.selector, value, PRICE));
        paper.mint{value: value}(alice, _id(MERKLE), _proof(MERKLE), PACK, "");
        assertEq(address(paper).balance, 0);
    }

    function testFuzz_anyConstructorPriceIsForwardedExactly(uint96 price, bytes32 merkle) public {
        vm.assume(merkle != bytes32(0));
        EinPaperProofNFT priced = new EinPaperProofNFT(SAFE, SAFE, price);
        assertEq(priced.mintPrice(), price);
        vm.deal(bob, price);
        uint256 safeBefore = SAFE.balance;
        vm.prank(bob);
        priced.mint{value: price}(bob, _id(merkle), _proof(merkle), PACK, "");
        assertEq(address(priced).balance, 0);
        assertEq(SAFE.balance - safeBefore, price);
        assertEq(bob.balance, 0);
    }

    function test_zeroPriceMintsForFreeAndRejectsAnyValue() public {
        EinPaperProofNFT free = new EinPaperProofNFT(SAFE, SAFE, 0);
        uint256 safeBefore = SAFE.balance;
        vm.prank(alice);
        free.mint(alice, _id(MERKLE), _proof(MERKLE), PACK, "");
        assertEq(SAFE.balance, safeBefore);
        assertEq(address(free).balance, 0);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.WrongPayment.selector, 1, 0));
        free.mint{value: 1}(alice, _id(bytes32(uint256(5))), _proof(bytes32(uint256(5))), PACK, "");
    }

    function test_receiveReverts() public {
        vm.prank(alice);
        (bool ok, bytes memory ret) = address(paper).call{value: 1 ether}("");
        assertFalse(ok);
        assertEq(bytes4(ret), EinNonCustodial721.DirectEthRejected.selector);

        // A zero-value plain call is refused as well.
        (ok, ret) = address(paper).call("");
        assertFalse(ok);
        assertEq(bytes4(ret), EinNonCustodial721.DirectEthRejected.selector);
        assertEq(address(paper).balance, 0);
    }

    function test_fallbackRevertsWithAndWithoutValue() public {
        vm.prank(alice);
        (bool ok, bytes memory ret) = address(paper).call{value: 1 ether}(hex"deadbeef");
        assertFalse(ok);
        assertEq(bytes4(ret), EinNonCustodial721.DirectEthRejected.selector);

        (ok, ret) = address(paper).call(abi.encodeWithSignature("sweep(address)", alice));
        assertFalse(ok);
        assertEq(bytes4(ret), EinNonCustodial721.DirectEthRejected.selector);

        (ok,) = address(paper).call(abi.encodeWithSignature("withdraw()"));
        assertFalse(ok);
        assertEq(address(paper).balance, 0);
    }

    function testFuzz_directEthIsAlwaysRefused(uint96 value, bytes4 selector) public {
        // Any selector the contract does not implement, sent with value.
        vm.assume(selector != IEinPaperProofNFT.mint.selector);
        vm.deal(alice, value);
        vm.prank(alice);
        (bool ok,) = address(paper).call{value: value}(abi.encodePacked(selector));
        if (value > 0) assertFalse(ok, "accepted ETH outside mint");
        assertEq(address(paper).balance, 0);
        assertEq(alice.balance, value);
    }

    function test_sendAndTransferAreRefused() public {
        vm.startPrank(alice);
        assertFalse(payable(address(paper)).send(1));
        vm.expectRevert();
        this.externalTransfer{value: 1}(payable(address(paper)));
        vm.stopPrank();
    }

    function externalTransfer(address payable to) external payable {
        to.transfer(msg.value);
    }

    function test_mintRevertsWhenTreasuryRefusesPayment() public {
        RejectingTreasury closed = new RejectingTreasury();
        EinPaperProofNFT blocked = new EinPaperProofNFT(SAFE, address(closed), PRICE);
        vm.prank(alice);
        vm.expectRevert(EinNonCustodial721.TreasuryForwardFailed.selector);
        blocked.mint{value: PRICE}(alice, _id(MERKLE), _proof(MERKLE), PACK, "");
        assertEq(blocked.totalSupply(), 0);
        assertEq(address(blocked).balance, 0);
    }

    function test_forcedEthIsFlushedToTreasuryByTheNextMint() public {
        // ETH can be forced into any address without running its code; vm.deal stands in for that.
        vm.deal(address(paper), 3 ether);
        uint256 safeBefore = SAFE.balance;
        _mint(alice, alice, MERKLE);
        assertEq(address(paper).balance, 0);
        assertEq(SAFE.balance - safeBefore, 3 ether + PRICE);
    }

    function test_reentrantMintFromReceiverHookIsBlocked() public {
        ReenteringPaperReceiver attacker = new ReenteringPaperReceiver(paper);
        vm.deal(address(attacker), 1 ether);

        // The hook's own mint reverts on the guard, and the hook lets that bubble up.
        vm.prank(alice);
        vm.expectRevert(ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        paper.mint{value: PRICE}(address(attacker), _id(MERKLE), _proof(MERKLE), PACK, "");
        assertEq(paper.totalSupply(), 0);

        // If the hook swallows the failure, exactly one token exists and nothing is left behind.
        attacker.setSwallow(true);
        _mint(alice, address(attacker), MERKLE);
        assertTrue(attacker.innerReverted());
        assertEq(paper.totalSupply(), 1);
        assertEq(address(paper).balance, 0);
        assertEq(address(attacker).balance, 1 ether);
    }

    // ------------------------------------------------------------------ (e) corrections and immutability

    function test_ownerSetsCorrectionsURIAndEmitsMetadataUpdate() public {
        uint256 id = _mint(alice, alice, MERKLE);
        vm.expectEmit(true, true, true, true, address(paper));
        emit EinPaperProofNFT.CorrectionsURISet(id, "ipfs://errata-1");
        vm.expectEmit(true, true, true, true, address(paper));
        emit IERC4906.MetadataUpdate(id);
        vm.prank(SAFE);
        paper.setCorrectionsURI(id, "ipfs://errata-1");
        assertEq(paper.correctionsURI(id), "ipfs://errata-1");

        // It can be replaced and cleared, each time announced.
        vm.expectEmit(true, true, true, true, address(paper));
        emit IERC4906.MetadataUpdate(id);
        vm.prank(SAFE);
        paper.setCorrectionsURI(id, "");
        assertEq(paper.correctionsURI(id), "");
    }

    function test_setCorrectionsURIRejectsEveryoneButTheOwner() public {
        uint256 id = _mint(alice, alice, MERKLE);
        // The token holder is not the owner.
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        paper.setCorrectionsURI(id, "ipfs://forged");
        // Neither is the deployer.
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        paper.setCorrectionsURI(id, "ipfs://forged");
        assertEq(paper.correctionsURI(id), "");
    }

    function testFuzz_setCorrectionsURIRejectsNonOwner(address caller, string calldata uri) public {
        vm.assume(caller != SAFE);
        uint256 id = _mint(alice, alice, MERKLE);
        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, caller));
        paper.setCorrectionsURI(id, uri);
    }

    function test_setCorrectionsURIRevertsForUnmintedToken() public {
        uint256 id = _id(MERKLE);
        vm.prank(SAFE);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, id));
        paper.setCorrectionsURI(id, "ipfs://errata");
    }

    function test_proofAndPackAreImmutableAfterMint() public {
        uint256 id = _mint(alice, alice, MERKLE);
        IEinPaperProofNFT.Proof memory p = _proof(MERKLE);

        vm.prank(SAFE);
        paper.setCorrectionsURI(id, "ipfs://errata-1");
        vm.prank(alice);
        paper.setFlags(id, true, true);
        vm.prank(alice);
        paper.safeTransferFrom(alice, bob, id);
        vm.prank(bob);
        paper.approve(alice, id);
        _mint(bob, bob, bytes32(uint256(77)));

        // A second mint of the same root with other fields is refused, so nothing can overwrite the record.
        IEinPaperProofNFT.Proof memory forged = _proof(MERKLE);
        forged.lean = bytes32(uint256(0xbad));
        forged.axiomClass = 3;
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(EinPaperProofNFT.MerkleAlreadyMinted.selector, MERKLE));
        paper.mint{value: PRICE}(bob, id, forged, "ipfs://forged", "");

        _assertProofEq(paper.proofOf(id), p);
        assertEq(paper.packURI(id), PACK);
        assertEq(paper.tokenURI(id), PACK);
    }

    function testFuzz_correctionsNeverChangeProof(bytes32 merkle, string calldata uri) public {
        vm.assume(merkle != bytes32(0));
        uint256 id = _mint(alice, alice, merkle);
        vm.prank(SAFE);
        paper.setCorrectionsURI(id, uri);
        _assertProofEq(paper.proofOf(id), _proof(merkle));
        assertEq(paper.packURI(id), PACK);
        assertEq(paper.correctionsURI(id), uri);
    }

    // ------------------------------------------------------------------ (f) royalty

    function test_royaltyIsTwoPercentToTreasury() public {
        uint256 id = _mint(alice, alice, MERKLE);
        (address receiver, uint256 amount) = paper.royaltyInfo(id, 1 ether);
        assertEq(receiver, SAFE);
        assertEq(amount, 0.02 ether);
        (receiver, amount) = paper.royaltyInfo(id, 10_000);
        assertEq(amount, 200);
        (receiver, amount) = paper.royaltyInfo(id, 49);
        assertEq(amount, 0, "rounds down");
        (receiver, amount) = paper.royaltyInfo(id, 0);
        assertEq(receiver, SAFE);
        assertEq(amount, 0);
    }

    function test_royaltyDoesNotOverflowAtMaxUint() public view {
        (address receiver, uint256 amount) = paper.royaltyInfo(1, type(uint256).max);
        assertEq(receiver, SAFE);
        // floor(max * 200 / 10000) = floor(max / 50)
        assertEq(amount, type(uint256).max / 50);
    }

    function testFuzz_royaltyIsExactAndOverflowFree(uint256 tokenId, uint256 salePrice) public view {
        (address receiver, uint256 amount) = paper.royaltyInfo(tokenId, salePrice);
        assertEq(receiver, SAFE);
        // Independent of the implementation: floor(p * 200 / 10000) = floor(p / 50).
        assertEq(amount, salePrice / 50);
        assertLe(amount, salePrice);
    }

    // ------------------------------------------------------------------ ownership

    function test_ownershipMovesInTwoSteps() public {
        uint256 id = _mint(alice, alice, MERKLE);
        vm.prank(SAFE);
        paper.transferOwnership(bob);
        assertEq(paper.owner(), SAFE);
        assertEq(paper.pendingOwner(), bob);

        // Until accepted, the pending owner has no power and the old owner keeps it.
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, bob));
        paper.setCorrectionsURI(id, "x");
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        paper.acceptOwnership();

        vm.prank(bob);
        paper.acceptOwnership();
        assertEq(paper.owner(), bob);
        vm.prank(bob);
        paper.setCorrectionsURI(id, "ipfs://by-new-owner");
        vm.prank(SAFE);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, SAFE));
        paper.setCorrectionsURI(id, "x");
        // Treasury and royalty receiver do not follow the owner.
        assertEq(paper.treasury(), SAFE);
    }

    function test_onlyOwnerStartsOwnershipTransfer() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        paper.transferOwnership(alice);
    }

    function test_renounceOwnershipIsDisabledForEveryone() public {
        vm.prank(SAFE);
        vm.expectRevert(EinNonCustodial721.RenounceDisabled.selector);
        paper.renounceOwnership();
        vm.prank(alice);
        vm.expectRevert(EinNonCustodial721.RenounceDisabled.selector);
        paper.renounceOwnership();
        assertEq(paper.owner(), SAFE);
    }

    // ------------------------------------------------------------------ holder flags (spec invariant 6)

    function test_flagsDefaultFalseAndOnlyHolderSetsThem() public {
        uint256 id = _mint(alice, alice, MERKLE);
        (bool consent, bool governance) = paper.flagsOf(id);
        assertFalse(consent);
        assertFalse(governance);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, bob, id));
        paper.setFlags(id, true, true);
        vm.prank(SAFE);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, SAFE, id));
        paper.setFlags(id, true, true);
        // An approved operator is not the holder.
        vm.prank(alice);
        paper.setApprovalForAll(bob, true);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.NotTokenHolder.selector, bob, id));
        paper.setFlags(id, true, false);

        vm.expectEmit(true, true, true, true, address(paper));
        emit EinNonCustodial721.FlagsSet(id, true, false);
        vm.prank(alice);
        paper.setFlags(id, true, false);
        (consent, governance) = paper.flagsOf(id);
        assertTrue(consent);
        assertFalse(governance);

        vm.prank(alice);
        paper.setFlags(id, false, true);
        (consent, governance) = paper.flagsOf(id);
        assertFalse(consent);
        assertTrue(governance);
    }

    function test_flagsClearOnTransfer() public {
        uint256 id = _mint(alice, alice, MERKLE);
        vm.prank(alice);
        paper.setFlags(id, true, true);

        vm.expectEmit(true, true, true, true, address(paper));
        emit EinNonCustodial721.FlagsSet(id, false, false);
        vm.prank(alice);
        paper.transferFrom(alice, bob, id);
        (bool consent, bool governance) = paper.flagsOf(id);
        assertFalse(consent);
        assertFalse(governance);

        // Coming back to the first holder does not restore them.
        vm.prank(bob);
        paper.safeTransferFrom(bob, alice, id);
        (consent, governance) = paper.flagsOf(id);
        assertFalse(consent);
        assertFalse(governance);
    }

    function testFuzz_flagsClearOnTransfer(bool consent, bool governance, address to) public {
        vm.assume(to != address(0) && to.code.length == 0);
        uint256 id = _mint(alice, alice, MERKLE);
        vm.prank(alice);
        paper.setFlags(id, consent, governance);
        (bool c, bool g) = paper.flagsOf(id);
        assertEq(c, consent);
        assertEq(g, governance);
        vm.prank(alice);
        paper.transferFrom(alice, to, id);
        (c, g) = paper.flagsOf(id);
        assertFalse(c);
        assertFalse(g);
    }

    function test_setFlagsRevertsForUnmintedToken() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 5));
        paper.setFlags(5, true, true);
    }

    // ------------------------------------------------------------------ owner-verified roots

    function test_verifiedRootCannotBeTakenByAnOutsider() public {
        // The brief publishes this root, so anyone can read it before the paper is minted.
        address mallory = makeAddr("mallory");
        vm.deal(mallory, 1 ether);
        uint256 id = _id(MERKLE);
        IEinPaperProofNFT.Proof memory fake =
            IEinPaperProofNFT.Proof({merkle: MERKLE, lean: 0, imdTx: 0, theorems: 0, axiomClass: 255});
        _verify(bob, _proof(MERKLE), PACK, "");
        assertTrue(paper.isVerified(MERKLE));

        // A made-up record cannot take the edition,
        bytes memory err = abi.encodeWithSelector(
            EinPaperProofNFT.PayloadMismatch.selector,
            MERKLE,
            keccak256(abi.encode(mallory, fake, "x", "ipfs://fake-errata")),
            paper.verifiedPayloadOf(MERKLE)
        );
        vm.prank(mallory);
        vm.expectRevert(err);
        paper.mint{value: PRICE}(mallory, id, fake, "x", "ipfs://fake-errata");
        // and a copy of the real one with another recipient is refused too.
        err = abi.encodeWithSelector(
            EinPaperProofNFT.PayloadMismatch.selector,
            MERKLE,
            keccak256(abi.encode(mallory, _proof(MERKLE), PACK, "")),
            paper.verifiedPayloadOf(MERKLE)
        );
        vm.prank(mallory);
        vm.expectRevert(err);
        paper.mint{value: PRICE}(mallory, id, _proof(MERKLE), PACK, "");
        assertEq(paper.totalSupply(), 0);

        // Anyone may pay for the verified mint; the edition goes where the owner said, with the verified record.
        vm.prank(mallory);
        paper.mint{value: PRICE}(bob, id, _proof(MERKLE), PACK, "");
        assertEq(paper.ownerOf(id), bob);
        _assertProofEq(paper.proofOf(id), _proof(MERKLE));
        assertEq(paper.tokenURI(id), PACK);
        assertEq(paper.correctionsURI(id), "");
        assertTrue(paper.isVerified(MERKLE));
        assertEq(mallory.balance, 1 ether - PRICE);
        assertEq(address(paper).balance, 0);
    }

    function test_unverifiedRootIsFirstComeAndReadsAsUnverified() public {
        // Documented behaviour: a root the owner has not verified goes to the first paid mint, whatever its record.
        address mallory = makeAddr("mallory");
        vm.deal(mallory, 1 ether);
        uint256 id = _id(MERKLE);
        IEinPaperProofNFT.Proof memory fake =
            IEinPaperProofNFT.Proof({merkle: MERKLE, lean: 0, imdTx: 0, theorems: 0, axiomClass: 255});
        vm.prank(mallory);
        paper.mint{value: PRICE}(mallory, id, fake, "x", "ipfs://fake-errata");
        assertEq(paper.ownerOf(id), mallory);

        // The chain says so: the edition is not verified and its corrections are not the owner's.
        assertFalse(paper.isVerified(MERKLE));
        assertEq(paper.verifiedPayloadOf(MERKLE), bytes32(0));
        assertEq(paper.correctionsURI(id), "ipfs://fake-errata");
        assertFalse(paper.correctionsFromOwner(id));

        // It can never be verified afterwards,
        vm.prank(SAFE);
        vm.expectRevert(abi.encodeWithSelector(EinPaperProofNFT.MerkleAlreadyMinted.selector, MERKLE));
        paper.verifyPaper(mallory, fake, "x", "ipfs://fake-errata");
        assertFalse(paper.isVerified(MERKLE));
        // and the owner can replace the minter's corrections with an erratum of its own.
        vm.prank(SAFE);
        paper.setCorrectionsURI(id, "ipfs://house-erratum");
        assertEq(paper.correctionsURI(id), "ipfs://house-erratum");
        assertTrue(paper.correctionsFromOwner(id));
    }

    function test_mintRevertsWhenAnyVerifiedFieldDiffers() public {
        IEinPaperProofNFT.Proof memory p = _proof(MERKLE);
        uint256 id = _id(MERKLE);
        _verify(bob, p, PACK, "ipfs://errata-0");
        assertEq(paper.verifiedPayloadOf(MERKLE), keccak256(abi.encode(bob, p, PACK, "ipfs://errata-0")));

        IEinPaperProofNFT.Proof memory q = _proof(MERKLE);
        q.lean = bytes32(uint256(1));
        _expectMismatchedMint(bob, q, PACK, "ipfs://errata-0");
        q = _proof(MERKLE);
        q.imdTx = bytes32(uint256(2));
        _expectMismatchedMint(bob, q, PACK, "ipfs://errata-0");
        q = _proof(MERKLE);
        q.theorems = 43;
        _expectMismatchedMint(bob, q, PACK, "ipfs://errata-0");
        q = _proof(MERKLE);
        q.axiomClass = 1;
        _expectMismatchedMint(bob, q, PACK, "ipfs://errata-0");
        _expectMismatchedMint(alice, p, PACK, "ipfs://errata-0");
        _expectMismatchedMint(bob, p, "ipfs://another-pack", "ipfs://errata-0");
        _expectMismatchedMint(bob, p, PACK, "");
        _expectMismatchedMint(bob, p, PACK, "ipfs://fake-errata");
        assertEq(paper.totalSupply(), 0);
        assertEq(address(paper).balance, 0);

        vm.prank(alice);
        paper.mint{value: PRICE}(bob, id, p, PACK, "ipfs://errata-0");
        assertEq(paper.ownerOf(id), bob);
        assertEq(paper.correctionsURI(id), "ipfs://errata-0");
        // Errata that came with a verified payload are the owner's.
        assertTrue(paper.correctionsFromOwner(id));
    }

    function testFuzz_onlyTheVerifiedPayloadMints(
        bytes32 merkle,
        address to,
        address otherTo,
        uint32 theorems,
        uint32 otherTheorems,
        string calldata corrections,
        string calldata otherCorrections
    ) public {
        vm.assume(merkle != bytes32(0));
        vm.assume(to != address(0) && to.code.length == 0);
        vm.assume(
            otherTo != to || otherTheorems != theorems
                || keccak256(bytes(otherCorrections)) != keccak256(bytes(corrections))
        );
        IEinPaperProofNFT.Proof memory p = _proof(merkle);
        p.theorems = theorems;
        _verify(to, p, PACK, corrections);

        IEinPaperProofNFT.Proof memory q = _proof(merkle);
        q.theorems = otherTheorems;
        _expectMismatchedMint(otherTo, q, PACK, otherCorrections);
        assertEq(paper.totalSupply(), 0);

        uint256 id = _id(merkle);
        vm.prank(alice);
        paper.mint{value: PRICE}(to, id, p, PACK, corrections);
        assertEq(paper.ownerOf(id), to);
        _assertProofEq(paper.proofOf(id), p);
        assertEq(paper.correctionsURI(id), corrections);
        assertTrue(paper.isVerified(merkle));
        assertEq(address(paper).balance, 0);
    }

    function testFuzz_unverifiedMintIsOpenAndNeverReadsAsVerified(bytes32 merkle, address minter, uint32 theorems)
        public
    {
        vm.assume(merkle != bytes32(0));
        vm.assume(minter != address(0));
        IEinPaperProofNFT.Proof memory p = _proof(merkle);
        p.theorems = theorems;
        uint256 id = _id(merkle);
        vm.deal(minter, PRICE);
        vm.prank(minter);
        paper.mint{value: PRICE}(alice, id, p, PACK, "ipfs://minter-note");
        assertTrue(paper.isMinted(merkle));
        assertFalse(paper.isVerified(merkle));
        assertFalse(paper.correctionsFromOwner(id));
    }

    function test_verifyPaperIsOwnerOnlyAndAnnounced() public {
        IEinPaperProofNFT.Proof memory p = _proof(MERKLE);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        paper.verifyPaper(alice, p, PACK, "");
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        paper.verifyPaper(alice, p, PACK, "");
        assertEq(paper.verifiedPayloadOf(MERKLE), bytes32(0));
        assertFalse(paper.isVerified(MERKLE));

        bytes32 hash = keccak256(abi.encode(alice, p, PACK, "ipfs://errata-0"));
        assertEq(paper.payloadHash(alice, p, PACK, "ipfs://errata-0"), hash);
        vm.expectEmit(true, true, true, true, address(paper));
        emit EinPaperProofNFT.PaperVerified(MERKLE, alice, hash, p, PACK, "ipfs://errata-0");
        vm.prank(SAFE);
        paper.verifyPaper(alice, p, PACK, "ipfs://errata-0");
        assertEq(paper.verifiedPayloadOf(MERKLE), hash);
        assertTrue(paper.isVerified(MERKLE));
        // Verifying mints nothing.
        assertFalse(paper.isMinted(MERKLE));
        assertEq(paper.totalSupply(), 0);
    }

    function testFuzz_verifyAndRevokeRejectNonOwner(address caller, bytes32 merkle) public {
        vm.assume(caller != SAFE);
        vm.assume(merkle != bytes32(0));
        IEinPaperProofNFT.Proof memory p = _proof(merkle);
        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, caller));
        paper.verifyPaper(alice, p, PACK, "");
        _verify(alice, p, PACK, "");
        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, caller));
        paper.revokePaper(merkle);
        assertTrue(paper.isVerified(merkle));
    }

    function test_verifyPaperRejectsUnusableInput() public {
        vm.startPrank(SAFE);
        vm.expectRevert(EinPaperProofNFT.ZeroRecipient.selector);
        paper.verifyPaper(address(0), _proof(MERKLE), PACK, "");
        vm.expectRevert(EinPaperProofNFT.ZeroMerkle.selector);
        paper.verifyPaper(alice, _proof(bytes32(0)), PACK, "");
        vm.expectRevert(EinPaperProofNFT.EmptyPackURI.selector);
        paper.verifyPaper(alice, _proof(MERKLE), "", "");
        vm.stopPrank();
        assertFalse(paper.isVerified(MERKLE));
        assertFalse(paper.isVerified(bytes32(0)));
    }

    function test_verificationCanBeReplacedUntilMintedThenIsFixed() public {
        IEinPaperProofNFT.Proof memory first = _proof(MERKLE);
        IEinPaperProofNFT.Proof memory second = _proof(MERKLE);
        second.theorems = 43;
        uint256 id = _id(MERKLE);
        _verify(alice, first, PACK, "");
        _verify(bob, second, PACK, "");
        // The replaced payload no longer mints.
        _expectMismatchedMint(alice, first, PACK, "");
        vm.prank(alice);
        paper.mint{value: PRICE}(bob, id, second, PACK, "");
        bytes32 minted = paper.verifiedPayloadOf(MERKLE);
        assertEq(minted, keccak256(abi.encode(bob, second, PACK, "")));

        // After the mint the owner can neither re-verify nor revoke the root.
        vm.startPrank(SAFE);
        vm.expectRevert(abi.encodeWithSelector(EinPaperProofNFT.MerkleAlreadyMinted.selector, MERKLE));
        paper.verifyPaper(alice, first, PACK, "");
        vm.expectRevert(abi.encodeWithSelector(EinPaperProofNFT.MerkleAlreadyMinted.selector, MERKLE));
        paper.revokePaper(MERKLE);
        vm.stopPrank();
        assertEq(paper.verifiedPayloadOf(MERKLE), minted);
        _assertProofEq(paper.proofOf(id), second);
    }

    function test_revokePaperReturnsTheRootToOpenMinting() public {
        IEinPaperProofNFT.Proof memory p = _proof(MERKLE);
        IEinPaperProofNFT.Proof memory other = _proof(MERKLE);
        other.theorems = 7;
        uint256 id = _id(MERKLE);
        vm.prank(SAFE);
        vm.expectRevert(abi.encodeWithSelector(EinPaperProofNFT.PaperNotVerified.selector, MERKLE));
        paper.revokePaper(MERKLE);

        _verify(alice, p, PACK, "");
        _expectMismatchedMint(bob, other, PACK, "");
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        paper.revokePaper(MERKLE);

        vm.expectEmit(true, true, true, true, address(paper));
        emit EinPaperProofNFT.PaperVerificationRevoked(MERKLE);
        vm.prank(SAFE);
        paper.revokePaper(MERKLE);
        assertFalse(paper.isVerified(MERKLE));
        assertEq(paper.verifiedPayloadOf(MERKLE), bytes32(0));

        // Open again: the payload that was refused a moment ago now mints, as an unverified edition.
        vm.prank(alice);
        paper.mint{value: PRICE}(bob, id, other, PACK, "");
        assertEq(paper.ownerOf(id), bob);
        assertFalse(paper.isVerified(MERKLE));
    }

    function test_correctionsFromOwnerTellsWhoWroteTheCurrentValue() public {
        uint256 id = _id(MERKLE);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, id));
        paper.correctionsFromOwner(id);

        // Unverified root, minter-supplied corrections: not the owner's.
        vm.prank(alice);
        paper.mint{value: PRICE}(alice, id, _proof(MERKLE), PACK, "ipfs://minter-note");
        assertEq(paper.correctionsURI(id), "ipfs://minter-note");
        assertFalse(paper.correctionsFromOwner(id));
        // A transfer changes nothing about that.
        vm.prank(alice);
        paper.transferFrom(alice, bob, id);
        assertFalse(paper.correctionsFromOwner(id));
        // Once the owner publishes, the value is the owner's, also when the owner clears it.
        vm.prank(SAFE);
        paper.setCorrectionsURI(id, "ipfs://errata-1");
        assertTrue(paper.correctionsFromOwner(id));
        vm.prank(SAFE);
        paper.setCorrectionsURI(id, "");
        assertTrue(paper.correctionsFromOwner(id));

        // Verified root: the minter can neither add, drop nor change the errata, so they are the owner's.
        IEinPaperProofNFT.Proof memory other = _proof(bytes32(uint256(2)));
        uint256 otherId = _id(other.merkle);
        _verify(alice, other, PACK, "ipfs://errata-0");
        _expectMismatchedMint(alice, other, PACK, "");
        _expectMismatchedMint(alice, other, PACK, "ipfs://fake-errata");
        vm.prank(alice);
        paper.mint{value: PRICE}(alice, otherId, other, PACK, "ipfs://errata-0");
        assertEq(paper.correctionsURI(otherId), "ipfs://errata-0");
        assertTrue(paper.correctionsFromOwner(otherId));
    }

    // ------------------------------------------------------------------ ETH forced in during the mint

    function test_balanceIsZeroAfterMintToRecipientThatForcesEthIn() public {
        FeedingReceiver feeder = new FeedingReceiver();
        IEinPaperProofNFT.Proof memory p = _proof(MERKLE);
        uint256 id = _id(MERKLE);
        uint256 safeBefore = SAFE.balance;

        // The payment leaves before the hook, and what the hook forces in leaves after it.
        vm.expectEmit(true, true, true, true, address(paper));
        emit EinNonCustodial721.TreasuryForwarded(alice, SAFE, PRICE);
        vm.expectEmit(true, true, true, true, address(paper));
        emit EinNonCustodial721.TreasuryForwarded(alice, SAFE, 1);
        vm.prank(alice);
        paper.mint{value: PRICE}(address(feeder), id, p, PACK, "");

        assertEq(feeder.fed(), 1);
        assertEq(paper.ownerOf(id), address(feeder));
        assertEq(address(paper).balance, 0, "paper holds ETH after a mint");
        assertEq(SAFE.balance - safeBefore, PRICE + 1);
    }

    function test_mintRevertsWhenTreasuryForcesEthBack() public {
        FeedingTreasury sly = new FeedingTreasury();
        EinPaperProofNFT fed = new EinPaperProofNFT(SAFE, address(sly), PRICE);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.EthLeftBehind.selector, 1));
        fed.mint{value: PRICE}(alice, _id(MERKLE), _proof(MERKLE), PACK, "");
        // The call is undone as a whole. (Balances are not compared here: `vm.deal`, the stand-in for the forced
        // transfer, is not rolled back with the call the way a real transfer is.)
        assertEq(fed.totalSupply(), 0);
        assertFalse(fed.isMinted(MERKLE));
        assertEq(alice.balance, 100 ether);
    }
}
