// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Vm} from "forge-std/Vm.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IEinPaperProofNFT} from "../../src/interfaces/IEinPaperProofNFT.sol";
import {IEinTileBaseV2} from "../../src/interfaces/IEinTileBaseV2.sol";

/// @notice A treasury that refuses ETH.
contract RejectingTreasury {
    receive() external payable {
        revert("treasury closed");
    }
}

/// @notice A treasury that tries to mint again while it is being paid.
contract ReenteringTreasury {
    IEinTileBaseV2 public target;
    bool public attempted;
    bool public reentrySucceeded;

    function arm(IEinTileBaseV2 target_) external {
        target = target_;
    }

    receive() external payable {
        if (address(target) != address(0)) {
            attempted = true;
            // Pays with the ETH it just received.
            try target.mint{value: msg.value}(address(this), 999, 0, 0) {
                reentrySucceeded = true;
            } catch {}
        }
    }
}

/// @notice An ERC-721 receiver that accepts tokens and counts them.
contract GoodReceiver is IERC721Receiver {
    uint256 public received;

    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4) {
        ++received;
        return IERC721Receiver.onERC721Received.selector;
    }
}

/// @notice An ERC-721 receiver that forces 1 wei into the collection from inside its receive hook, after the mint
/// payment has already left. On a live chain it would create a contract with value that self-destructs to the
/// collection, which credits it without running its code; `vm.deal` stands in for that here.
contract FeedingReceiver is IERC721Receiver {
    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 public fed;

    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4) {
        VM.deal(msg.sender, msg.sender.balance + 1);
        ++fed;
        return IERC721Receiver.onERC721Received.selector;
    }

    receive() external payable {}
}

/// @notice A treasury that forces 1 wei back into the paying contract every time it is paid.
contract FeedingTreasury {
    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    receive() external payable {
        VM.deal(msg.sender, msg.sender.balance + 1);
    }
}

/// @notice A contract that is not an ERC-721 receiver.
contract NotAReceiver {}

/// @notice An ERC-721 receiver that re-enters the paper contract from its receive hook.
contract ReenteringPaperReceiver is IERC721Receiver {
    IEinPaperProofNFT public immutable paper;
    bool public swallow;
    bool public innerReverted;

    constructor(IEinPaperProofNFT paper_) {
        paper = paper_;
    }

    function setSwallow(bool swallow_) external {
        swallow = swallow_;
    }

    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4) {
        IEinPaperProofNFT.Proof memory p = IEinPaperProofNFT.Proof({
            merkle: keccak256("reentrant paper"), lean: bytes32(0), imdTx: bytes32(0), theorems: 1, axiomClass: 0
        });
        uint256 id = uint256(keccak256(abi.encodePacked(p.merkle)));
        uint256 price = paper.mintPrice();
        if (swallow) {
            try paper.mint{value: price}(address(this), id, p, "ipfs://reentrant", "") {}
            catch {
                innerReverted = true;
            }
        } else {
            paper.mint{value: price}(address(this), id, p, "ipfs://reentrant", "");
        }
        return IERC721Receiver.onERC721Received.selector;
    }

    receive() external payable {}
}

/// @notice A tile holder contract that re-enters `expand` and `mint` from its receive hook.
contract ReenteringTileHolder is IERC721Receiver {
    IEinTileBaseV2 public immutable tiles;
    uint256 public price;
    bool public reenter;
    uint256 public blockedCalls;

    constructor(IEinTileBaseV2 tiles_, uint256 price_) {
        tiles = tiles_;
        price = price_;
    }

    function setReenter(bool reenter_) external {
        reenter = reenter_;
    }

    function doExpand(uint256 tokenId, uint8 slot, uint64 child) external {
        tiles.expand{value: price}(tokenId, slot, child);
    }

    function onERC721Received(address, address, uint256 tokenId, bytes calldata) external returns (bytes4) {
        if (reenter) {
            try tiles.expand{value: price}(tokenId, 1, 4242) {}
            catch {
                ++blockedCalls;
            }
            try tiles.mint{value: price}(address(this), 4243, 0, 0) {}
            catch {
                ++blockedCalls;
            }
        }
        return IERC721Receiver.onERC721Received.selector;
    }

    receive() external payable {}
}

/// @notice Stand-in for an ERC-6551 account implementation: any contract with code.
contract MockAccountImplementation {
    function ping() external pure returns (uint256) {
        return 6551;
    }
}

library Bits {
    function popcount(uint8 x) internal pure returns (uint256 n) {
        while (x != 0) {
            n += x & 1;
            x >>= 1;
        }
    }
}
