// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {EinNonCustodial721} from "../src/EinNonCustodial721.sol";
import {EinPaperProofNFT} from "../src/EinPaperProofNFT.sol";
import {IEinPaperProofNFT} from "../src/interfaces/IEinPaperProofNFT.sol";
import {EinTileBaseV2} from "../src/EinTileBaseV2.sol";
import {SwitchableTreasury, RecordingNFTReceiver, EtherForcer, BouncingTreasury} from "./utils/CallbackFixtures.sol";

/// @notice Regression for the zero-balance defect reported against the first build: ETH forced in by a real
/// SELFDESTRUCT (no cheatcode) from inside the recipient's hook, or by the treasury while it is being paid.
contract ForcedEtherTest is Test {
    address internal constant SAFE = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 internal constant PRICE = 0.005 ether;
    uint256 internal constant ID = uint256(keccak256(abi.encodePacked(bytes32(uint256(1)))));

    address internal payer;
    SwitchableTreasury internal treasury;
    RecordingNFTReceiver internal receiver;
    EtherForcer internal forcer;

    function setUp() public {
        payer = makeAddr("forced-ether-payer");
        vm.deal(payer, 100 ether);
        treasury = new SwitchableTreasury();
        receiver = new RecordingNFTReceiver();
        forcer = new EtherForcer();
    }

    function _proof() internal pure returns (IEinPaperProofNFT.Proof memory p) {
        p.merkle = bytes32(uint256(1));
    }

    /// Mints a paper, mints a tile and expands it, all to a recipient whose hook forces `amount` wei in.
    function _forceDuringEveryEntryPoint(uint256 price, uint256 amount) internal {
        EinPaperProofNFT paper = new EinPaperProofNFT(SAFE, address(treasury), price);
        EinTileBaseV2 tiles = new EinTileBaseV2(SAFE, address(treasury), price);
        vm.deal(address(forcer), 3 * amount);
        receiver.setForcedWei(forcer, amount);

        vm.prank(payer);
        paper.mint{value: price}(address(receiver), ID, _proof(), "ipfs://pack", "");
        assertEq(address(paper).balance, 0, "paper mint left ETH behind");
        assertEq(treasury.received(), price + amount);

        vm.prank(payer);
        tiles.mint{value: price}(address(receiver), 0, 0, 0);
        assertEq(address(tiles).balance, 0, "tile mint left ETH behind");
        assertEq(treasury.received(), 2 * (price + amount));

        vm.deal(address(receiver), price);
        receiver.execute(address(tiles), price, abi.encodeCall(tiles.expand, (1, 1, 1)));
        assertEq(address(tiles).balance, 0, "expansion left ETH behind");
        assertEq(address(treasury).balance, 3 * (price + amount));
        assertEq(address(forcer).balance, 0, "the scenario forced nothing");
        assertEq(receiver.calls(), 3);
    }

    /// forge-config: default.fuzz.runs = 256
    function testFuzz_ethForcedInByTheRecipientLeavesInTheSameCall(uint96 price, uint96 amount) public {
        price = uint96(bound(price, 0, 10 ether));
        amount = uint96(bound(amount, 1, type(uint96).max));
        _forceDuringEveryEntryPoint(price, amount);
    }

    function test_oneWeiForcedIntoAFreeOrPaidMintLeavesInTheSameCall() public {
        _forceDuringEveryEntryPoint(PRICE, 1);
        assertEq(treasury.payments(), 6);
    }

    function test_freeMintForwardsOnlyWhatTheRecipientForcedIn() public {
        _forceDuringEveryEntryPoint(0, 1);
        assertEq(treasury.payments(), 3, "an empty push reached the treasury");
    }

    /// The payment is accepted, the second push is not: nothing may survive.
    function test_treasuryRefusingOnlyTheForcedEthUndoesTheMint() public {
        EinPaperProofNFT paper = new EinPaperProofNFT(SAFE, address(treasury), 0);
        vm.deal(address(forcer), 1);
        receiver.setForcedWei(forcer, 1);
        treasury.setRejecting(true); // a free mint pays nothing first, so only the forced wei meets the refusal
        vm.expectRevert(EinNonCustodial721.TreasuryForwardFailed.selector);
        paper.mint(address(receiver), ID, _proof(), "ipfs://pack", "");
        assertEq(paper.totalSupply(), 0);
        assertFalse(paper.isMinted(bytes32(uint256(1))));
        assertEq(receiver.calls(), 0);
        assertEq(address(forcer).balance, 1);
    }

    /// The second push flushes a treasury's first bounce; one that bounces every time must revert the call.
    /// forge-config: default.fuzz.runs = 32
    function testFuzz_treasuryThatForcesEthBackCannotLeaveABalance(bool viaTile) public {
        BouncingTreasury bouncing = new BouncingTreasury(1);
        EinNonCustodial721 collection = viaTile
            ? EinNonCustodial721(new EinTileBaseV2(SAFE, address(bouncing), PRICE))
            : EinNonCustodial721(new EinPaperProofNFT(SAFE, address(bouncing), PRICE));
        bytes memory data = viaTile
            ? abi.encodeCall(EinTileBaseV2.mint, (payer, 7, 0, 0))
            : abi.encodeCall(EinPaperProofNFT.mint, (payer, ID, _proof(), "ipfs://pack", ""));
        uint256 balance = payer.balance;
        vm.prank(payer);
        (bool ok, bytes memory reason) = address(collection).call{value: PRICE}(data);
        assertFalse(ok);
        assertEq(reason, abi.encodeWithSelector(EinNonCustodial721.EthLeftBehind.selector, 1));
        assertEq(payer.balance, balance, "payer not refunded");
        assertEq(collection.totalSupply(), 0);
        assertEq(collection.balanceOf(payer), 0);
        assertEq(address(collection).balance, 0);
        assertEq(bouncing.payments(), 0);
        if (viaTile) assertEq(EinTileBaseV2(payable(address(collection))).tokenOfTile(7), 0);
        else assertFalse(EinPaperProofNFT(payable(address(collection))).isMinted(bytes32(uint256(1))));
    }

    /// Expansion against a treasury that starts bouncing after the parent exists.
    function test_expandRevertsWholeWhenTreasuryStartsForcingEthBack() public {
        BouncingTreasury bouncing = new BouncingTreasury(2);
        EinTileBaseV2 tiles = new EinTileBaseV2(SAFE, address(bouncing), PRICE);
        vm.startPrank(payer);
        tiles.mint{value: PRICE}(payer, 0, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(EinNonCustodial721.EthLeftBehind.selector, 1));
        tiles.expand{value: PRICE}(1, 1, 1);
        vm.stopPrank();
        (,, uint8 mask) = tiles.tile(1);
        assertEq(mask, 0);
        assertEq(tiles.expansionsOf(1), 0);
        assertEq(tiles.childAt(1, 1), 0);
        assertEq(tiles.tokenOfTile(1), 0);
        assertEq(tiles.totalSupply(), 1);
        assertEq(address(tiles).balance, 0);
        assertEq(address(bouncing).balance, PRICE);
    }
}
