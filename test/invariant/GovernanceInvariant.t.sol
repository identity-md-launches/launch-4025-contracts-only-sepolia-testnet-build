// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {EinNonCustodial721} from "../../src/EinNonCustodial721.sol";
import {EinPaperProofNFT} from "../../src/EinPaperProofNFT.sol";
import {IEinPaperProofNFT} from "../../src/interfaces/IEinPaperProofNFT.sol";
import {EinTileBaseV2} from "../../src/EinTileBaseV2.sol";
import {MockAccountImplementation} from "../utils/Helpers.sol";

contract GovernanceHandler is Test {
    EinPaperProofNFT public immutable paper;
    EinTileBaseV2 public immutable tiles;
    uint256 public immutable id;
    address[3] public candidates;
    address[2] public modelOwner;
    address[2] public modelPending;
    address[2] public implementations;
    address public modelImplementation;
    bytes32 public correctionsHash;
    bytes32 public immutable proofHash;
    uint256 public accepted;
    uint256 public corrections;
    uint256 public rejected;
    address public accountBefore;

    constructor(EinPaperProofNFT paper_, EinTileBaseV2 tiles_, uint256 id_, address safe) {
        paper = paper_;
        tiles = tiles_;
        id = id_;
        candidates = [safe, makeAddr("governor-one"), makeAddr("governor-two")];
        modelOwner = [safe, safe];
        implementations = [address(new MockAccountImplementation()), address(new MockAccountImplementation())];
        proofHash = keccak256(abi.encode(paper_.proofOf(id_)));
        correctionsHash = keccak256("");
    }

    function _collection(uint256 kind) private view returns (EinNonCustodial721) {
        return kind == 0 ? EinNonCustodial721(payable(address(paper))) : EinNonCustodial721(payable(address(tiles)));
    }

    function _stranger(uint256 kind) private view returns (address) {
        return modelOwner[kind] == candidates[0] ? candidates[1] : candidates[0];
    }

    function proposeOwner(bool tileCollection, uint8 toSeed, bool authorized) external {
        uint256 kind = tileCollection ? 1 : 0;
        EinNonCustodial721 collection = _collection(kind);
        address caller = authorized ? modelOwner[kind] : _stranger(kind);
        uint256 choice = bound(toSeed, 0, 3);
        address to = choice == 3 ? address(0) : candidates[choice];
        vm.prank(caller);
        if (!authorized) vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, caller));
        collection.transferOwnership(to);
        if (authorized) modelPending[kind] = to;
        else ++rejected;
    }

    function acceptOwner(bool tileCollection, uint8 callerSeed, bool usePending) external {
        uint256 kind = tileCollection ? 1 : 0;
        address caller =
            usePending && modelPending[kind] != address(0) ? modelPending[kind] : candidates[callerSeed % 3];
        EinNonCustodial721 collection = _collection(kind);
        bool allowed = caller == modelPending[kind];
        vm.prank(caller);
        if (!allowed) vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, caller));
        collection.acceptOwnership();
        if (allowed) {
            modelOwner[kind] = caller;
            modelPending[kind] = address(0);
            ++accepted;
        } else {
            ++rejected;
        }
    }

    function setCorrections(string calldata uri, bool authorized) external {
        address caller = authorized ? modelOwner[0] : _stranger(0);
        vm.recordLogs();
        vm.prank(caller);
        if (!authorized) vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, caller));
        paper.setCorrectionsURI(id, uri);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        if (authorized) {
            // MetadataUpdate(uint256) has NO indexed tokenId. Validate the actual ABI, not just a signature.
            assertEq(logs.length, 2);
            assertEq(logs[0].emitter, address(paper));
            assertEq(logs[0].topics.length, 2);
            assertEq(logs[0].topics[0], keccak256("CorrectionsURISet(uint256,string)"));
            assertEq(logs[0].topics[1], bytes32(id));
            assertEq(logs[0].data, abi.encode(uri));
            assertEq(logs[1].emitter, address(paper));
            assertEq(logs[1].topics.length, 1);
            assertEq(logs[1].topics[0], keccak256("MetadataUpdate(uint256)"));
            assertEq(logs[1].data, abi.encode(id));
            correctionsHash = keccak256(bytes(uri));
            ++corrections;
        } else {
            assertEq(logs.length, 0);
            ++rejected;
        }
    }

    function configureAccount(uint8 implementationSeed, bool authorized) external {
        uint256 choice = bound(implementationSeed, 0, 3);
        address implementation = choice < 2 ? implementations[choice] : choice == 2 ? address(0) : candidates[1];
        address caller = authorized ? modelOwner[1] : _stranger(1);
        bytes memory failure;
        if (!authorized) {
            failure = abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, caller);
        } else if (modelImplementation != address(0)) {
            failure = abi.encodeWithSelector(EinTileBaseV2.AccountImplementationAlreadySet.selector);
        } else if (choice >= 2) {
            failure = abi.encodeWithSelector(EinTileBaseV2.AccountImplementationHasNoCode.selector, implementation);
        }
        vm.prank(caller);
        if (failure.length != 0) vm.expectRevert(failure);
        tiles.setAccountImplementation(implementation);
        if (failure.length == 0) {
            modelImplementation = implementation;
            accountBefore = tiles.account(type(uint256).max);
        } else {
            ++rejected;
        }
    }

    function renounce(bool tileCollection, uint8 callerSeed) external {
        EinNonCustodial721 collection = _collection(tileCollection ? 1 : 0);
        vm.prank(candidates[callerSeed % 3]);
        vm.expectRevert(EinNonCustodial721.RenounceDisabled.selector);
        collection.renounceOwnership();
        ++rejected;
    }
}

/// forge-config: default.invariant.runs = 256
/// forge-config: default.invariant.depth = 96
contract GovernanceInvariantTest is Test {
    address internal constant SAFE = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 internal constant PRICE = 0.005 ether;
    EinPaperProofNFT internal paper;
    EinTileBaseV2 internal tiles;
    GovernanceHandler internal handler;
    uint256 internal id;
    uint256 internal treasuryBalance;

    function setUp() public {
        paper = new EinPaperProofNFT(SAFE, SAFE, PRICE);
        tiles = new EinTileBaseV2(SAFE, SAFE, PRICE);
        IEinPaperProofNFT.Proof memory p = IEinPaperProofNFT.Proof({
            merkle: bytes32(uint256(1)),
            lean: bytes32(type(uint256).max),
            imdTx: bytes32(uint256(2)),
            theorems: type(uint32).max,
            axiomClass: type(uint8).max
        });
        id = uint256(keccak256(abi.encodePacked(p.merkle)));
        address holder = makeAddr("governance-token-holder");
        paper.mint{value: PRICE}(holder, id, p, "ipfs://governance-immutable", "");
        tiles.mint{value: PRICE}(holder, 0, 0, 0);
        treasuryBalance = SAFE.balance;
        handler = new GovernanceHandler(paper, tiles, id, SAFE);
        targetContract(address(handler));
        bytes4[] memory selectors = new bytes4[](5);
        selectors[0] = GovernanceHandler.proposeOwner.selector;
        selectors[1] = GovernanceHandler.acceptOwner.selector;
        selectors[2] = GovernanceHandler.setCorrections.selector;
        selectors[3] = GovernanceHandler.configureAccount.selector;
        selectors[4] = GovernanceHandler.renounce.selector;
        targetSelector(FuzzSelector(address(handler), selectors));
    }

    function invariant_onlyCurrentGovernorCanChangeAuthorizedState() public view {
        assertEq(paper.owner(), handler.modelOwner(0));
        assertEq(tiles.owner(), handler.modelOwner(1));
        assertEq(paper.pendingOwner(), handler.modelPending(0));
        assertEq(tiles.pendingOwner(), handler.modelPending(1));
        assertEq(tiles.accountImplementation(), handler.modelImplementation());
        assertEq(keccak256(bytes(paper.correctionsURI(id))), handler.correctionsHash());
        assertEq(keccak256(abi.encode(paper.proofOf(id))), handler.proofHash());
        assertEq(paper.packURI(id), "ipfs://governance-immutable");
        if (handler.modelImplementation() != address(0)) {
            assertEq(tiles.account(type(uint256).max), handler.accountBefore());
        }
        assertEq(paper.treasury(), SAFE);
        assertEq(tiles.treasury(), SAFE);
        assertEq(paper.mintPrice(), PRICE);
        assertEq(tiles.mintPrice(), PRICE);
        assertEq(paper.totalSupply(), 1);
        assertEq(tiles.totalSupply(), 1);
        assertEq(address(paper).balance, 0);
        assertEq(address(tiles).balance, 0);
        assertEq(SAFE.balance, treasuryBalance);
        (address paperReceiver, uint256 paperRoyalty) = paper.royaltyInfo(id, type(uint256).max);
        (address tileReceiver, uint256 tileRoyalty) = tiles.royaltyInfo(1, type(uint256).max);
        assertEq(paperReceiver, SAFE);
        assertEq(tileReceiver, SAFE);
        assertEq(paperRoyalty, type(uint256).max / 50);
        assertEq(tileRoyalty, type(uint256).max / 50);
    }

    function test_governanceHandlerExercisesCancellationReplacementAndOneTimeSetup() public {
        handler.proposeOwner(false, 1, true);
        handler.proposeOwner(false, 2, true);
        handler.acceptOwner(false, 1, false); // replaced nominee cannot accept
        handler.proposeOwner(false, 3, true); // cancellation
        handler.acceptOwner(false, 2, false);
        handler.proposeOwner(false, 1, true);
        handler.acceptOwner(false, 0, true);
        handler.setCorrections("ipfs://new-governor", true);
        handler.setCorrections("ipfs://former-governor", false);
        handler.proposeOwner(true, 2, true);
        handler.acceptOwner(true, 0, true);
        handler.configureAccount(2, true); // zero does not consume one-time write
        handler.configureAccount(0, true);
        handler.proposeOwner(true, 1, true);
        handler.acceptOwner(true, 0, true);
        handler.configureAccount(1, true); // a new owner cannot replace the implementation
        assertEq(handler.accepted(), 3);
        assertEq(handler.corrections(), 1);
        assertEq(handler.rejected(), 5);
        invariant_onlyCurrentGovernorCanChangeAuthorizedState();
    }
}
