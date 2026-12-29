// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deploy} from "../script/Deploy.s.sol";
import {EinPaperProofNFT} from "../src/EinPaperProofNFT.sol";
import {EinTileBaseV2} from "../src/EinTileBaseV2.sol";

/// @notice Stands in for the launch factory: deploys init code with CREATE2, as the launch does.
contract FactoryProbe {
    function deploy(bytes memory code, bytes32 salt) external returns (address created) {
        assembly ("memory-safe") {
            created := create2(0, add(code, 32), mload(code), salt)
        }
        require(created != address(0), "constructor failed");
    }
}

contract DeployTest is Test {
    // The address exactly as the brief writes it.
    address internal constant BRIEF_SAFE = address(uint160(0x00293a101c65a367263141e0f354f1c6fcd190cef3));

    function test_scriptConstantsAreTheBriefsValues() public {
        Deploy script = new Deploy();
        assertEq(script.CHAIN_ID(), 11155111);
        assertEq(script.OWNER(), BRIEF_SAFE);
        assertEq(script.TREASURY(), BRIEF_SAFE);
        assertEq(script.PAPER_MINT_PRICE(), 0.005 ether);
        assertEq(script.TILE_MINT_PRICE(), 0.005 ether);
    }

    function test_runRefusesEveryChainButSepolia() public {
        Deploy script = new Deploy();
        // The local test chain is not Sepolia.
        vm.expectRevert(abi.encodeWithSelector(Deploy.WrongChain.selector, 31337, 11155111));
        script.run();
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(Deploy.WrongChain.selector, 1, 11155111));
        script.run();
    }

    function testFuzz_runRefusesOtherChains(uint64 chainId) public {
        vm.assume(chainId != 11155111);
        Deploy script = new Deploy();
        vm.chainId(chainId);
        vm.expectRevert(abi.encodeWithSelector(Deploy.WrongChain.selector, uint256(chainId), 11155111));
        script.run();
    }

    function test_runDeploysOnSepolia() public {
        Deploy script = new Deploy();
        vm.chainId(11155111);
        (EinPaperProofNFT paper, EinTileBaseV2 tiles) = script.run();
        assertGt(address(paper).code.length, 0);
        assertGt(address(tiles).code.length, 0);
        assertEq(paper.owner(), BRIEF_SAFE);
        assertEq(tiles.owner(), BRIEF_SAFE);
        assertEq(paper.treasury(), BRIEF_SAFE);
        assertEq(tiles.treasury(), BRIEF_SAFE);
    }

    function test_deployConfiguresBothContracts() public {
        Deploy script = new Deploy();
        (EinPaperProofNFT paper, EinTileBaseV2 tiles) = script.deploy();

        assertEq(paper.owner(), BRIEF_SAFE);
        assertEq(paper.treasury(), BRIEF_SAFE);
        assertEq(paper.mintPrice(), 0.005 ether);
        assertEq(paper.name(), "EIN Paper Proof");
        assertEq(paper.symbol(), "EINP");
        assertEq(paper.totalSupply(), 0);

        assertEq(tiles.owner(), BRIEF_SAFE);
        assertEq(tiles.treasury(), BRIEF_SAFE);
        assertEq(tiles.mintPrice(), 0.005 ether);
        assertEq(tiles.name(), "EIN Tile Base v2");
        assertEq(tiles.symbol(), "EINTB");
        assertEq(tiles.totalSupply(), 0);

        // Whoever deploys gains nothing.
        assertTrue(paper.owner() != address(script) && paper.owner() != address(this));
        assertTrue(tiles.owner() != address(script) && tiles.owner() != address(this));
        assertEq(paper.pendingOwner(), address(0));
        assertEq(tiles.pendingOwner(), address(0));
    }

    /// The launch deploys each contract from a factory with CREATE2 on a chain where nothing else exists, and
    /// refuses runtime above EIP-170 or code that can reach DELEGATECALL, CALLCODE or SELFDESTRUCT.
    function test_factoryStyleDeploymentMeetsLaunchLimits() public {
        FactoryProbe factory = new FactoryProbe();
        bytes memory args = abi.encode(BRIEF_SAFE, BRIEF_SAFE, uint256(0.005 ether));
        bytes[2] memory codes = [
            bytes.concat(type(EinPaperProofNFT).creationCode, args),
            bytes.concat(type(EinTileBaseV2).creationCode, args)
        ];
        for (uint256 i = 0; i < codes.length; ++i) {
            assertLe(codes[i].length, 49_152, "init code too large");
            address deployed = factory.deploy(codes[i], bytes32(i));
            assertEq(EinPaperProofNFT(payable(deployed)).owner(), BRIEF_SAFE, "factory must not own it");
            assertTrue(EinPaperProofNFT(payable(deployed)).owner() != address(factory));
            _assertRuntimeAllowed(deployed.code);
        }
    }

    function _assertRuntimeAllowed(bytes memory code) internal pure {
        assertGt(code.length, 0, "missing runtime");
        assertLe(code.length, 24_576, "runtime exceeds EIP-170");
        bool reachable = true;
        for (uint256 j = 0; j < code.length; ++j) {
            uint8 op = uint8(code[j]);
            if (op == 0x5b) reachable = true;
            if (op >= 0x60 && op <= 0x7f) {
                j += op - 0x5f;
                continue;
            }
            if (reachable) assertTrue(op != 0xf4 && op != 0xf2 && op != 0xff, "forbidden opcode");
            if (op == 0x00 || op == 0x56 || op == 0xf3 || op == 0xfd || op == 0xfe || op == 0xff) reachable = false;
        }
    }
}
