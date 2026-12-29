// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {EinNonCustodial721} from "../../src/EinNonCustodial721.sol";
import {EinPaperProofNFT} from "../../src/EinPaperProofNFT.sol";
import {IEinPaperProofNFT} from "../../src/interfaces/IEinPaperProofNFT.sol";

/// @notice Drives the paper contract through random sequences of valid and invalid calls, keeping its own record
/// of what must be true. Every invalid call is expected to revert with its exact error.
contract PaperHandler is Test {
    EinPaperProofNFT public immutable paper;
    address public immutable safe;
    uint256 public immutable price;
    uint256 public immutable safeStart;

    address[] internal actors;
    uint256[] public ids;
    mapping(uint256 id => IEinPaperProofNFT.Proof proof) internal snapshots;
    mapping(uint256 id => bytes32 hash) public packHash;
    mapping(uint256 id => bytes32 hash) public correctionsHash;
    mapping(uint256 id => bool set) public consentGhost;
    mapping(uint256 id => bool set) public governanceGhost;
    uint256 public forced;
    uint256 public refusedCalls;
    uint256 public metadataUpdates;

    constructor(EinPaperProofNFT paper_) {
        paper = paper_;
        safe = paper_.treasury();
        price = paper_.mintPrice();
        safeStart = safe.balance;
        for (uint256 i = 0; i < 5; ++i) {
            actors.push(makeAddr(string.concat("paper-actor-", vm.toString(i))));
        }
    }

    function count() external view returns (uint256) {
        return ids.length;
    }

    function snapshot(uint256 id) external view returns (IEinPaperProofNFT.Proof memory) {
        return snapshots[id];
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

    function _merkle(bytes32 merkle, uint256 seed) internal pure returns (bytes32) {
        // A small space on odd seeds so duplicates are common, the full space otherwise.
        if (seed % 2 == 1) return bytes32(bound(uint256(merkle), 1, 24));
        return merkle == bytes32(0) ? keccak256(abi.encode(seed)) : merkle;
    }

    function mint(
        uint256 seed,
        bytes32 merkle,
        bytes32 lean,
        bytes32 imdTx,
        uint32 theorems,
        uint8 axiomClass,
        uint64 forcedWei
    ) external {
        merkle = _merkle(merkle, seed);
        address actor = _actor(seed);
        IEinPaperProofNFT.Proof memory p = IEinPaperProofNFT.Proof({
            merkle: merkle, lean: lean, imdTx: imdTx, theorems: theorems, axiomClass: axiomClass
        });
        uint256 id = uint256(keccak256(abi.encodePacked(merkle)));
        string memory pack = string.concat("ipfs://pack/", vm.toString(merkle));
        vm.deal(actor, price);

        if (paper.isMinted(merkle)) {
            vm.prank(actor);
            vm.expectRevert(abi.encodeWithSelector(EinPaperProofNFT.MerkleAlreadyMinted.selector, merkle));
            paper.mint{value: price}(actor, id, p, pack, "");
            return;
        }

        if (forcedWei % 4 == 0 && forcedWei != 0) {
            // ETH credited without running the contract's code (as a self-destruct or block reward would).
            vm.deal(address(paper), forcedWei);
            forced += forcedWei;
        }
        vm.prank(actor);
        paper.mint{value: price}(actor, id, p, pack, "");
        assertEq(address(paper).balance, 0, "balance after mint");

        ids.push(id);
        snapshots[id] = p;
        packHash[id] = keccak256(bytes(pack));
        correctionsHash[id] = keccak256("");
    }

    function mintWrongId(uint256 seed, bytes32 merkle, uint256 wrongId) external {
        merkle = _merkle(merkle, seed);
        uint256 id = uint256(keccak256(abi.encodePacked(merkle)));
        if (wrongId == id) return;
        address actor = _actor(seed);
        IEinPaperProofNFT.Proof memory p =
            IEinPaperProofNFT.Proof({merkle: merkle, lean: 0, imdTx: 0, theorems: 0, axiomClass: 0});
        vm.deal(actor, price);
        vm.prank(actor);
        vm.expectRevert(abi.encodeWithSelector(EinPaperProofNFT.TokenIdMismatch.selector, wrongId, id));
        paper.mint{value: price}(actor, wrongId, p, "ipfs://x", "");
    }

    function mintWrongValue(uint256 seed, bytes32 merkle, uint96 value) external {
        if (value == price) return;
        merkle = _merkle(merkle, seed);
        address actor = _actor(seed);
        IEinPaperProofNFT.Proof memory p =
            IEinPaperProofNFT.Proof({merkle: merkle, lean: 0, imdTx: 0, theorems: 0, axiomClass: 0});
        vm.deal(actor, value);
        vm.prank(actor);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.WrongPayment.selector, uint256(value), price));
        paper.mint{value: value}(actor, uint256(keccak256(abi.encodePacked(merkle))), p, "ipfs://x", "");
    }

    function pushEth(uint256 seed, uint96 value, bool withData) external {
        address actor = _actor(seed);
        vm.deal(actor, value);
        vm.prank(actor);
        (bool ok,) = address(paper).call{value: value}(withData ? bytes(hex"deadbeef") : bytes(""));
        assertFalse(ok, "direct ETH accepted");
        ++refusedCalls;
    }

    function setCorrections(uint256 seed, string calldata uri) external {
        if (ids.length == 0) return;
        uint256 id = ids[seed % ids.length];
        vm.prank(safe);
        paper.setCorrectionsURI(id, uri);
        correctionsHash[id] = keccak256(bytes(uri));
        ++metadataUpdates;
    }

    function setCorrectionsAsStranger(uint256 seed, string calldata uri) external {
        if (ids.length == 0) return;
        uint256 id = ids[seed % ids.length];
        address actor = _actor(seed);
        vm.prank(actor);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, actor));
        paper.setCorrectionsURI(id, uri);
    }

    function transfer(uint256 seed, uint256 toSeed) external {
        if (ids.length == 0) return;
        uint256 id = ids[seed % ids.length];
        address from = paper.ownerOf(id);
        vm.prank(from);
        paper.transferFrom(from, _actor(toSeed), id);
        consentGhost[id] = false;
        governanceGhost[id] = false;
    }

    function setFlags(uint256 seed, bool consent, bool governance) external {
        if (ids.length == 0) return;
        uint256 id = ids[seed % ids.length];
        vm.prank(paper.ownerOf(id));
        paper.setFlags(id, consent, governance);
        consentGhost[id] = consent;
        governanceGhost[id] = governance;
    }
}

contract PaperInvariantTest is Test {
    address internal constant SAFE = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 internal constant PRICE = 0.005 ether;

    EinPaperProofNFT internal paper;
    PaperHandler internal handler;

    function setUp() public {
        paper = new EinPaperProofNFT(SAFE, SAFE, PRICE);
        handler = new PaperHandler(paper);
        targetContract(address(handler));
        bytes4[] memory selectors = new bytes4[](8);
        selectors[0] = PaperHandler.mint.selector;
        selectors[1] = PaperHandler.mintWrongId.selector;
        selectors[2] = PaperHandler.mintWrongValue.selector;
        selectors[3] = PaperHandler.pushEth.selector;
        selectors[4] = PaperHandler.setCorrections.selector;
        selectors[5] = PaperHandler.setCorrectionsAsStranger.selector;
        selectors[6] = PaperHandler.transfer.selector;
        selectors[7] = PaperHandler.setFlags.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    /// (b) The contract never holds ETH between calls.
    function invariant_contractHoldsNoEth() public view {
        assertEq(address(paper).balance, 0);
    }

    /// (b) Every wei paid for a mint, and every wei forced in, reached the treasury. Nothing went anywhere else.
    function invariant_treasuryReceivedEveryWei() public view {
        assertEq(SAFE.balance, handler.safeStart() + handler.count() * PRICE + handler.forced());
    }

    /// (a) + (e) Each token id is the hash of its Merkle root and its record is what was written at mint.
    function invariant_tokenIdIsMerkleHashAndProofIsImmutable() public view {
        uint256 n = handler.count();
        for (uint256 i = 0; i < n; ++i) {
            uint256 id = handler.ids(i);
            IEinPaperProofNFT.Proof memory stored = paper.proofOf(id);
            IEinPaperProofNFT.Proof memory minted = handler.snapshot(id);
            assertEq(id, uint256(keccak256(abi.encodePacked(stored.merkle))));
            assertEq(keccak256(abi.encode(stored)), keccak256(abi.encode(minted)));
            assertEq(keccak256(bytes(paper.packURI(id))), handler.packHash(id));
            assertTrue(paper.isMinted(stored.merkle));
            assertTrue(paper.ownerOf(id) != address(0));
        }
    }

    /// (a) One token per unique Merkle root, all of them held by the actors that were given them.
    function invariant_supplyIsOnePerMerkle() public view {
        assertEq(paper.totalSupply(), handler.count());
        uint256 held;
        for (uint256 i = 0; i < handler.actorCount(); ++i) {
            held += paper.balanceOf(handler.actorAt(i));
        }
        assertEq(held, handler.count());
    }

    /// (e) Corrections change only through the owner; flags only through the holder and clear on transfer.
    function invariant_correctionsAndFlagsFollowTheirOnlyWriters() public view {
        uint256 n = handler.count();
        for (uint256 i = 0; i < n; ++i) {
            uint256 id = handler.ids(i);
            assertEq(keccak256(bytes(paper.correctionsURI(id))), handler.correctionsHash(id));
            (bool consent, bool governance) = paper.flagsOf(id);
            assertEq(consent, handler.consentGhost(id));
            assertEq(governance, handler.governanceGhost(id));
        }
    }

    /// (f) Owner, treasury, price and royalty are fixed whatever happens.
    function invariant_configurationNeverChanges() public view {
        assertEq(paper.owner(), SAFE);
        assertEq(paper.treasury(), SAFE);
        assertEq(paper.mintPrice(), PRICE);
        (address receiver, uint256 amount) = paper.royaltyInfo(0, type(uint256).max);
        assertEq(receiver, SAFE);
        assertEq(amount, type(uint256).max / 50);
    }
}
