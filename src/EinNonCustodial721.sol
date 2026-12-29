// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC721Utils} from "@openzeppelin/contracts/token/ERC721/utils/ERC721Utils.sol";
import {ERC2981} from "@openzeppelin/contracts/token/common/ERC2981.sol";
import {IERC4906} from "@openzeppelin/contracts/interfaces/IERC4906.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title EinNonCustodial721
/// @notice Shared base of the two EIN Paper-to-NFT v2 collections: an OpenZeppelin ERC-721 with a fixed ERC-2981
/// royalty, ERC-4906 metadata events, two-step ownership and a mint payment that never rests in the contract.
/// @dev Design law of the brief: no protocol token, no proxy, no custom cryptography, no admin fund sweep and no
/// held ETH. Every payable entry point requires `msg.value == mintPrice` and pushes the contract's whole balance to
/// the immutable treasury, before and again after the recipient's ERC-721 hook, and reverts rather than return with
/// a balance; `receive()` and `fallback()` revert.
abstract contract EinNonCustodial721 is IERC4906, ERC721, ERC2981, Ownable2Step, ReentrancyGuard {
    /// @notice ERC-2981 royalty in basis points (2%), paid to the treasury.
    uint96 public constant ROYALTY_BPS = 200;

    /// @dev ERC-165 id of ERC-4906.
    bytes4 private constant ERC4906_INTERFACE_ID = 0x49064906;

    uint8 private constant FLAG_CONSENT = 0x01;
    uint8 private constant FLAG_GOVERNANCE = 0x02;

    string private constant LICENCE = "CC BY-NC 4.0; commercial licensing on application";

    /// @dev Receiver of every mint payment and of the royalty. Fixed at construction.
    address private immutable _treasury;

    /// @dev Exact wei each mint (and each tile expansion) must carry. Fixed at construction.
    uint256 private immutable _mintPrice;

    /// @dev Tokens minted so far. Nothing burns, so this is also the live supply.
    uint256 private _totalSupply;

    /// @dev Holder-set signalling bits per token (bit0 consent, bit1 governance). Cleared on every transfer.
    mapping(uint256 tokenId => uint8 flags) private _flags;

    /// @notice The treasury argument was the zero address.
    error ZeroTreasury();
    /// @notice `msg.value` was not exactly the mint price.
    error WrongPayment(uint256 sent, uint256 required);
    /// @notice The treasury refused the forwarded payment; the whole call is undone.
    error TreasuryForwardFailed();
    /// @notice ETH was still in the contract at the end of a mint or expansion; the whole call is undone.
    error EthLeftBehind(uint256 balance);
    /// @notice ETH or unknown calldata was sent outside `mint`/`expand`.
    error DirectEthRejected();
    /// @notice The caller does not hold the token.
    error NotTokenHolder(address caller, uint256 tokenId);
    /// @notice Ownership cannot be renounced: the owner's duties would be lost for good.
    error RenounceDisabled();

    /// @notice `amount` wei left the contract for the treasury during a mint or expansion paid by `payer`.
    event TreasuryForwarded(address indexed payer, address indexed treasury, uint256 amount);
    /// @notice The holder's signalling flags of `tokenId` changed (also emitted when a transfer clears them).
    event FlagsSet(uint256 indexed tokenId, bool consent, bool governance);

    /// @param name_ ERC-721 collection name.
    /// @param symbol_ ERC-721 collection symbol.
    /// @param owner_ Initial owner (the House Safe). Never `msg.sender`: a factory deploys these contracts.
    /// @param treasury_ Immutable receiver of mint payments and royalties (the House Safe).
    /// @param mintPrice_ Exact wei per mint. Zero makes minting free.
    constructor(string memory name_, string memory symbol_, address owner_, address treasury_, uint256 mintPrice_)
        ERC721(name_, symbol_)
        Ownable(owner_)
    {
        if (treasury_ == address(0)) revert ZeroTreasury();
        _treasury = treasury_;
        _mintPrice = mintPrice_;
        _setDefaultRoyalty(treasury_, ROYALTY_BPS);
    }

    /// @notice Plain ETH transfers are refused: the contract holds no funds.
    receive() external payable {
        revert DirectEthRejected();
    }

    /// @notice Unknown selectors are refused, with or without value.
    fallback() external payable {
        revert DirectEthRejected();
    }

    /// @notice Number of tokens minted. Starts at zero; tokens are never burned.
    function totalSupply() external view returns (uint256) {
        return _totalSupply;
    }

    /// @notice Sets the holder's two signalling flags for `tokenId`.
    /// @dev The flags carry no on-chain power. They default to false and are cleared by every transfer, so a flag
    /// that reads true was always set by the current holder. Only the holder may set them, not an approved operator.
    function setFlags(uint256 tokenId, bool consent, bool governance) external {
        address caller = _msgSender();
        if (ownerOf(tokenId) != caller) revert NotTokenHolder(caller, tokenId);
        _flags[tokenId] = (consent ? FLAG_CONSENT : 0) | (governance ? FLAG_GOVERNANCE : 0);
        emit FlagsSet(tokenId, consent, governance);
    }

    /// @notice The current holder's signalling flags for `tokenId`.
    function flagsOf(uint256 tokenId) external view returns (bool consent, bool governance) {
        _requireOwned(tokenId);
        uint8 flags = _flags[tokenId];
        consent = (flags & FLAG_CONSENT) != 0;
        governance = (flags & FLAG_GOVERNANCE) != 0;
    }

    /// @notice Disabled. Ownership moves only through the two-step transfer.
    function renounceOwnership() public pure override {
        revert RenounceDisabled();
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId)
        public
        view
        virtual
        override(ERC721, ERC2981, IERC165)
        returns (bool)
    {
        return interfaceId == ERC4906_INTERFACE_ID || super.supportsInterface(interfaceId);
    }

    function _treasuryAddress() internal view returns (address) {
        return _treasury;
    }

    function _price() internal view returns (uint256) {
        return _mintPrice;
    }

    function _licenceText() internal pure returns (string memory) {
        return LICENCE;
    }

    function _minted() internal view returns (uint256) {
        return _totalSupply;
    }

    /// @dev Reverts unless the call carries exactly the mint price.
    function _requireExactPayment() internal view {
        if (msg.value != _mintPrice) revert WrongPayment(msg.value, _mintPrice);
    }

    /// @dev Checks-effects-interactions tail shared by every minting path: record the token, push the contract's
    /// whole balance to the treasury, run the ERC-721 receiver check on `to`, then push again whatever that hook
    /// forced in. Callers hold the reentrancy lock and have written all of their own state before calling this.
    function _mintForwardAndCheck(address to, uint256 tokenId) internal {
        unchecked {
            // One increment per mint transaction: it cannot reach 2^256.
            ++_totalSupply;
        }
        // The receiver check `_safeMint` would make is made below, after the payment has left the contract.
        // forge-lint: disable-next-line(unsafe-oz-erc721-mint)
        _mint(to, tokenId);
        _forwardToTreasury();
        ERC721Utils.checkOnERC721Received(_msgSender(), address(0), to, tokenId, "");
        // The hook ran with the balance at zero, but it can credit this address without running its code (a
        // contract created with value that self-destructs here). Whatever it left goes to the treasury as well.
        _forwardToTreasury();
        // Only the treasury runs after the last forward. If it sent ETH back the same way, undo the call.
        if (address(this).balance != 0) revert EthLeftBehind(address(this).balance);
    }

    /// @dev Sends the whole balance, which is `msg.value` unless ETH was forced in (a self-destructing contract or
    /// a block reward can credit any address without running its code). Forwarding the balance instead of
    /// `msg.value` keeps "balance is zero after every mint" true even then, without any sweep function. Returns at
    /// once when there is nothing to send.
    function _forwardToTreasury() private {
        uint256 amount = address(this).balance;
        if (amount == 0) return;
        emit TreasuryForwarded(_msgSender(), _treasury, amount);
        (bool ok,) = _treasury.call{value: amount}("");
        if (!ok) revert TreasuryForwardFailed();
    }

    /// @dev Clears the holder flags whenever a token changes hands.
    function _update(address to, uint256 tokenId, address auth) internal virtual override returns (address from) {
        if (_flags[tokenId] != 0) {
            // Flags are only ever set on a token that is held, so this is a transfer, never a mint.
            delete _flags[tokenId];
            emit FlagsSet(tokenId, false, false);
        }
        from = super._update(to, tokenId, auth);
    }
}
