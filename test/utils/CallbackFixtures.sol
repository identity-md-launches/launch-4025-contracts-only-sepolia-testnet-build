// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {EinNonCustodial721} from "../../src/EinNonCustodial721.sol";

/// @dev Test-only treasury; can refuse payment after the collection already has holders.
contract SwitchableTreasury {
    bool public rejecting;
    uint256 public payments;
    uint256 public received;

    error PaymentRefused();
    event PaymentReceived(address indexed collection, uint256 amount);

    function setRejecting(bool value) external {
        rejecting = value;
    }

    receive() external payable {
        if (rejecting) revert PaymentRefused();
        ++payments;
        received += msg.value;
        emit PaymentReceived(msg.sender, msg.value);
    }
}

/// @dev Holds no code after construction: credits `target` with its value without running the target's code.
contract SelfDestructingPayment {
    constructor(address payable target) payable {
        selfdestruct(target);
    }
}

/// @dev Forces its own ETH into a contract that refuses transfers, the way it can be done on a live chain.
contract EtherForcer {
    function force(address payable target, uint256 amount) external {
        new SelfDestructingPayment{value: amount}(target);
    }

    receive() external payable {}
}

/// @dev Treasury that forces ETH back at the payer. `bounceFrom` picks the first payment that bounces (1 = every).
contract BouncingTreasury {
    uint256 public immutable bounceFrom;
    uint256 public payments;

    constructor(uint256 bounceFrom_) {
        bounceFrom = bounceFrom_;
    }

    receive() external payable {
        if (++payments >= bounceFrom) new SelfDestructingPayment{value: 1 wei}(payable(msg.sender));
    }
}

/// @dev All four distinct ERC721Utils failure paths plus an accepting, observable hook.
contract RecordingNFTReceiver is IERC721Receiver {
    enum Mode {
        Accept,
        WrongSelector,
        Reason,
        Empty,
        Panic
    }
    Mode public mode;
    uint256 public calls;
    address public operator;
    address public from;
    uint256 public tokenId;
    bytes public data;
    uint256 public collectionBalance;
    uint256 public supply;
    address public holder;
    EtherForcer public forcer;
    uint256 public forcedWei;

    error ReceiverRefused(uint256 id);
    event TokenReceived(address indexed collection, uint256 indexed id, uint256 supply);

    function setMode(Mode value) external {
        mode = value;
    }

    /// @dev From now on every mint received forces `amount` wei into the collection from inside the hook.
    function setForcedWei(EtherForcer forcer_, uint256 amount) external {
        forcer = forcer_;
        forcedWei = amount;
    }

    function execute(address target, uint256 value, bytes calldata callData) external returns (bytes memory result) {
        bool ok;
        (ok, result) = target.call{value: value}(callData);
        if (!ok) {
            assembly ("memory-safe") { revert(add(result, 32), mload(result)) }
        }
    }

    function onERC721Received(address operator_, address from_, uint256 id, bytes calldata data_)
        external
        returns (bytes4)
    {
        if (mode == Mode.Reason) revert ReceiverRefused(id);
        if (mode == Mode.Empty) {
            assembly ("memory-safe") { revert(0, 0) }
        }
        if (mode == Mode.Panic) assert(false);
        ++calls;
        operator = operator_;
        from = from_;
        tokenId = id;
        data = data_;
        collectionBalance = msg.sender.balance;
        EinNonCustodial721 collection = EinNonCustodial721(payable(msg.sender));
        supply = collection.totalSupply();
        holder = collection.ownerOf(id);
        emit TokenReceived(msg.sender, id, supply);
        if (forcedWei != 0 && from_ == address(0)) forcer.force(payable(msg.sender), forcedWei);
        return mode == Mode.WrongSelector ? bytes4(0) : IERC721Receiver.onERC721Received.selector;
    }
}

/// @dev Can be the treasury, an NFT recipient, or both. A successful nested call is never hidden.
contract CallbackReentrantProbe is IERC721Receiver {
    address public target;
    bytes public callData;
    uint256 public callValue;
    bool public propagate;
    bool public succeeded;
    bytes public returned;
    uint256 public attempts;
    uint256 public treasuryCalls;
    uint256 public receiverCalls;
    bool private entered;

    event NestedCall(bool succeeded, bytes returned);

    function arm(address target_, bytes calldata data_, uint256 value_, bool propagate_) external {
        target = target_;
        callData = data_;
        callValue = value_;
        propagate = propagate_;
    }

    function execute(address target_, uint256 value_, bytes calldata data_) external returns (bytes memory result) {
        bool ok;
        (ok, result) = target_.call{value: value_}(data_);
        if (!ok) {
            assembly ("memory-safe") { revert(add(result, 32), mload(result)) }
        }
    }

    receive() external payable {
        ++treasuryCalls;
        _attempt();
    }

    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4) {
        ++receiverCalls;
        _attempt();
        return IERC721Receiver.onERC721Received.selector;
    }

    function _attempt() private {
        if (target == address(0) || entered) return;
        entered = true;
        ++attempts;
        (succeeded, returned) = target.call{value: callValue}(callData);
        emit NestedCall(succeeded, returned);
        if (!succeeded && propagate) {
            bytes memory reason = returned;
            assembly ("memory-safe") { revert(add(reason, 32), mload(reason)) }
        }
        entered = false;
    }
}
