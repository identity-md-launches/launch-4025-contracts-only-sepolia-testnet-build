// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {WalletGas} from "./utils/WalletGas.sol";
import {
    SwitchableTreasury,
    RecordingNFTReceiver,
    CallbackReentrantProbe,
    EtherForcer
} from "./utils/CallbackFixtures.sol";
import {EinPaperProofNFT} from "../src/EinPaperProofNFT.sol";
import {IEinPaperProofNFT} from "../src/interfaces/IEinPaperProofNFT.sol";
import {EinTileBaseV2} from "../src/EinTileBaseV2.sol";

/// @notice Exercise every mint path using the supplied wallet gas binary-search helper.
/// Treasury CALL failures and ERC721 receiver try/catch must revert the entire operation.
contract CollectionWalletGasTest is WalletGas {
    address internal constant SAFE = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 internal constant PRICE = 0.005 ether;
    address internal payer;
    SwitchableTreasury internal treasury;
    RecordingNFTReceiver internal receiver;
    EinPaperProofNFT internal paper;
    EinTileBaseV2 internal tiles;

    function setUp() public {
        payer = makeAddr("wallet-gas-payer");
        vm.deal(payer, 10 ether);
        treasury = new SwitchableTreasury();
        receiver = new RecordingNFTReceiver();
        paper = new EinPaperProofNFT(SAFE, address(treasury), PRICE);
        tiles = new EinTileBaseV2(SAFE, address(treasury), PRICE);
    }

    function _mintData(EinPaperProofNFT target, address to, bytes32 merkle) internal pure returns (bytes memory) {
        IEinPaperProofNFT.Proof memory p = IEinPaperProofNFT.Proof({
            merkle: merkle, lean: bytes32(uint256(2)), imdTx: bytes32(uint256(3)), theorems: 42, axiomClass: 0
        });
        return abi.encodeCall(
            target.mint, (to, uint256(keccak256(abi.encodePacked(merkle))), p, "ipfs://pack", "ipfs://errata")
        );
    }

    function test_paperMintAtWalletGasWithContractTreasuryAndRecipient() public {
        assertSameAtWalletGas(payer, address(paper), PRICE, _mintData(paper, address(receiver), bytes32(uint256(1))));
        assertEq(paper.totalSupply(), 0, "helper must restore snapshots");
        assertEq(receiver.calls(), 0);
        assertEq(treasury.received(), 0);
    }

    function test_tileMintAtWalletGasWithContractTreasuryAndRecipient() public {
        assertSameAtWalletGas(payer, address(tiles), PRICE, abi.encodeCall(tiles.mint, (address(receiver), 0, 0, 0x3e)));
        assertEq(tiles.totalSupply(), 0);
        assertEq(tiles.tokenOfTile(0), 0);
    }

    function test_expandAtWalletGasIncludesTreasuryAndReceiverWork() public {
        vm.prank(payer);
        tiles.mint{value: PRICE}(address(receiver), 0, 0, 0);
        vm.deal(address(receiver), PRICE);
        assertSameAtWalletGas(
            address(receiver), address(tiles), PRICE, abi.encodeCall(tiles.expand, (1, 5, 732_433_546_689_074))
        );
        assertEq(tiles.expansionsOf(1), 0);
        assertEq(tiles.totalSupply(), 1);
        assertEq(treasury.received(), PRICE);
    }

    function test_freeMintAtWalletGasStillExecutesReceiver() public {
        EinPaperProofNFT free = new EinPaperProofNFT(SAFE, address(treasury), 0);
        treasury.setRejecting(true);
        assertSameAtWalletGas(payer, address(free), _mintData(free, address(receiver), bytes32(uint256(1))));
    }

    function test_forcedBalanceIsFlushedAtWalletGasEvenWhenMintIsFree() public {
        EinTileBaseV2 free = new EinTileBaseV2(SAFE, address(treasury), 0);
        vm.deal(address(free), 17 wei);
        assertSameAtWalletGas(payer, address(free), abi.encodeCall(free.mint, (address(receiver), 0, 0, 0)));
        assertEq(address(free).balance, 17 wei, "snapshot restores prefunded balance");
    }

    function test_freeExpansionAtWalletGasStillExecutesReceiver() public {
        EinTileBaseV2 free = new EinTileBaseV2(SAFE, address(treasury), 0);
        free.mint(address(receiver), 0, 0, 0);
        assertSameAtWalletGas(address(receiver), address(free), abi.encodeCall(free.expand, (1, 1, 1)));
    }

    function test_safeTransferWithoutDataAtWalletGasChecksReceiver() public {
        vm.prank(payer);
        tiles.mint{value: PRICE}(payer, 0, 0, 0);
        vm.prank(payer);
        tiles.setFlags(1, true, true);
        assertSameAtWalletGas(
            payer,
            address(tiles),
            abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", payer, address(receiver), 1)
        );
        assertEq(tiles.ownerOf(1), payer);
        (bool consent, bool governance) = tiles.flagsOf(1);
        assertTrue(consent && governance);
    }

    function test_safeTransferWithDataAtWalletGasChecksReceiverAndApproval() public {
        bytes32 merkle = bytes32(uint256(1));
        vm.prank(payer);
        (bool ok,) = address(paper).call{value: PRICE}(_mintData(paper, payer, merkle));
        assertTrue(ok);
        uint256 id = uint256(keccak256(abi.encodePacked(merkle)));
        address operator = makeAddr("wallet-gas-operator");
        vm.prank(payer);
        paper.approve(operator, id);
        assertSameAtWalletGas(
            operator,
            address(paper),
            abi.encodeWithSignature(
                "safeTransferFrom(address,address,uint256,bytes)", payer, address(receiver), id, hex"000102ff"
            )
        );
        assertEq(paper.getApproved(id), operator);
    }

    /// The balance check and second treasury push after the receiver hook must also happen at a wallet's gas.
    function test_ethForcedInByReceiverIsStillForwardedAtWalletGas() public {
        EtherForcer forcer = new EtherForcer();
        vm.deal(address(forcer), 1 ether);
        receiver.setForcedWei(forcer, 9 wei);
        assertSameAtWalletGas(payer, address(paper), PRICE, _mintData(paper, address(receiver), bytes32(uint256(1))));
        assertSameAtWalletGas(payer, address(tiles), PRICE, abi.encodeCall(tiles.mint, (address(receiver), 0, 0, 0)));

        vm.prank(payer);
        tiles.mint{value: PRICE}(address(receiver), 0, 0, 0);
        assertEq(treasury.received(), PRICE + 9 wei, "the scenario did not reach the second push");
        vm.deal(address(receiver), PRICE);
        assertSameAtWalletGas(address(receiver), address(tiles), PRICE, abi.encodeCall(tiles.expand, (1, 1, 1)));
    }

    function test_verifiedPaperMintAtWalletGas() public {
        bytes32 merkle = bytes32(uint256(1));
        IEinPaperProofNFT.Proof memory p = IEinPaperProofNFT.Proof({
            merkle: merkle, lean: bytes32(uint256(2)), imdTx: bytes32(uint256(3)), theorems: 42, axiomClass: 0
        });
        vm.prank(SAFE);
        paper.verifyPaper(address(receiver), p, "ipfs://pack", "ipfs://errata");
        assertSameAtWalletGas(payer, address(paper), PRICE, _mintData(paper, address(receiver), merkle));
    }

    function test_rejectedNestedMintCannotTurnIntoSkippedOuterMintAtWalletGas() public {
        CallbackReentrantProbe probe = new CallbackReentrantProbe();
        probe.arm(address(paper), _mintData(paper, address(probe), bytes32(uint256(2))), PRICE, false);
        vm.deal(address(probe), PRICE);
        assertSameAtWalletGas(payer, address(paper), PRICE, _mintData(paper, address(probe), bytes32(uint256(1))));
    }
}
