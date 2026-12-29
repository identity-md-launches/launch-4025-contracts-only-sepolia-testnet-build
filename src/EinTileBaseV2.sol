// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Create2} from "@openzeppelin/contracts/utils/Create2.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {EinNonCustodial721} from "./EinNonCustodial721.sol";
import {IEinTileBaseV2} from "./interfaces/IEinTileBaseV2.sol";

/// @title EIN Tile Base v2 (EINTB)
/// @notice ERC-721 tiles over the L=18 Earth grid (~1 m^2 places). Each `tileId18` below 732,433,546,689,075 can
/// be occupied by one token only. A tile carries a 6-bit neighbour mask: bit 0 marks the bundled link, bits 1..5
/// are the five slots its holder can grow a child tile into with `expand`. Bit 0 is written by `expand` alone, so
/// a tile reads as a bundled child of `parentId` only if that parent's holder grew it, at most five per parent.
/// @dev Token ids are sequential from 1; id 0 means "no parent". The contract does not know the grid's geometry:
/// a slot index names the neighbour direction, and whether `childTile18` really borders the parent is for the
/// caller and off-chain readers to establish.
contract EinTileBaseV2 is EinNonCustodial721, IEinTileBaseV2 {
    /// @notice Number of L=18 tiles (205 * c14). Valid tile ids are `0 .. MAX_TILES - 1`, so it is also the supply cap.
    uint64 public constant MAX_TILES = 732_433_546_689_075;

    /// @notice `parentId` of a tile minted without a parent.
    uint256 public constant NO_PARENT = 0;

    /// @notice Bit 0 of `mask6`: the bundled link. Set on every child created by `expand` and by nothing else.
    uint8 public constant BUNDLED_BIT = 0x01;

    /// @notice All six neighbour bits. A mask above this value is not a 6-neighbour mask.
    uint8 public constant MASK6_ALL = 0x3f;

    /// @notice A tile can be expanded at most five times, once per slot 1..5.
    uint8 public constant MAX_EXPANSIONS = 5;

    /// @notice The canonical ERC-6551 registry, at the same address on every chain.
    address public constant ERC6551_REGISTRY = 0x000000006551c19487814612e58FE06813775758;

    /// @notice Salt used for every token bound account of this collection.
    bytes32 public constant ACCOUNT_SALT = bytes32(0);

    /// @dev Creation code of the proxy the registry deploys, before and after the implementation address.
    bytes20 private constant ERC6551_PROXY_HEADER = hex"3d60ad80600a3d3981f3363d3d373d3d3d363d73";
    bytes15 private constant ERC6551_PROXY_FOOTER = hex"5af43d82803e903d91602b57fd5bf3";

    struct TileData {
        uint64 tileId18;
        uint64 parentId;
        uint8 mask6;
        uint8 expansions;
    }

    mapping(uint256 tokenId => TileData data) private _tiles;

    /// @dev Occupancy: token id holding each tile, zero while the tile is free.
    mapping(uint64 tileId18 => uint256 tokenId) private _tokenOfTile;

    /// @dev Children created by `expand`, by parent token and slot.
    mapping(uint256 parentId => mapping(uint8 slot => uint256 childId)) private _childAt;

    /// @dev ERC-6551 account implementation. Written once by the owner, then fixed.
    address private _accountImplementation;

    /// @notice `tileId18` is not below `MAX_TILES`.
    error TileOutOfRange(uint64 tileId18);
    /// @notice `tileId18` already belongs to a token.
    error TileOccupied(uint64 tileId18);
    /// @notice `mask6` has bits above the six neighbour bits.
    error InvalidMask(uint8 mask6);
    /// @notice `slot` is not one of the expansion slots 1..5 (slot 0 is the bundled link).
    error InvalidSlot(uint8 slot);
    /// @notice `mint` was given bit 0 of `mask6`. The bundled link is written by `expand` only.
    error BundledBitReserved();
    /// @notice The slot's bit is already set on the tile.
    error SlotTaken(uint256 tokenId, uint8 slot);
    /// @notice The tile has been expanded five times.
    error ExpansionLimitReached(uint256 tokenId);
    /// @notice The owner has not set the ERC-6551 account implementation yet.
    error AccountImplementationNotSet();
    /// @notice The ERC-6551 account implementation was already set and cannot change.
    error AccountImplementationAlreadySet();
    /// @notice The proposed ERC-6551 account implementation has no code on this chain.
    error AccountImplementationHasNoCode(address implementation);

    /// @notice A tile was minted directly. A non-zero `parentId` is a link declared by that parent's holder, who
    /// was the minter; it is not an expansion and the tile is not bundled.
    event TileMinted(
        uint256 indexed tokenId, uint64 indexed tileId18, uint256 indexed parentId, uint8 mask6, address to
    );
    /// @notice The holder of `tokenId` grew `childId` (on `childTile18`) into `slot`.
    event Expanded(uint256 indexed tokenId, uint8 indexed slot, uint256 indexed childId, uint64 childTile18);
    /// @notice The owner fixed the ERC-6551 account implementation.
    event AccountImplementationSet(address indexed implementation);

    /// @param owner_ Initial owner (the House Safe). Its one power is the one-time `setAccountImplementation`.
    /// @param treasury_ Immutable receiver of mint payments and the 2% royalty (the House Safe).
    /// @param mintPrice_ Exact wei per mint and per expansion.
    constructor(address owner_, address treasury_, uint256 mintPrice_)
        EinNonCustodial721("EIN Tile Base v2", "EINTB", owner_, treasury_, mintPrice_)
    {}

    /// @inheritdoc IEinTileBaseV2
    /// @dev Open to any caller that pays exactly `mintPrice()`. Slot bits 1..5 of `mask6` are stored as given and
    /// are closed to `expand`; bit 0 (bundled) is refused, because only `expand` writes it. A non-zero `parentId`
    /// must be a token the caller currently holds (an approved operator is refused): nobody can attach a tile to
    /// someone else's. Such a link does not touch the parent, takes no slot and is never bundled.
    function mint(address to, uint64 tileId18, uint256 parentId, uint8 mask6) external payable nonReentrant {
        _requireExactPayment();
        if (mask6 > MASK6_ALL) revert InvalidMask(mask6);
        if ((mask6 & BUNDLED_BIT) != 0) revert BundledBitReserved();
        if (parentId != NO_PARENT) {
            address caller = _msgSender();
            if (ownerOf(parentId) != caller) revert NotTokenHolder(caller, parentId);
        }

        // An existing parent id is at most the supply, which is at most MAX_TILES, so the checked cast cannot fail.
        uint256 tokenId = _occupy(tileId18, SafeCast.toUint64(parentId), mask6);
        emit TileMinted(tokenId, tileId18, parentId, mask6, to);

        _mintForwardAndCheck(to, tokenId);
    }

    /// @inheritdoc IEinTileBaseV2
    /// @dev Only the current holder of `tokenId` (not an approved operator) may call, paying exactly `mintPrice()`.
    /// Sets bit `slot` on the parent and mints the child tile to the holder with the bundled bit set.
    function expand(uint256 tokenId, uint8 slot, uint64 childTile18) external payable nonReentrant {
        _requireExactPayment();
        address holder = _msgSender();
        if (ownerOf(tokenId) != holder) revert NotTokenHolder(holder, tokenId);
        if (slot == 0 || slot > MAX_EXPANSIONS) revert InvalidSlot(slot);

        TileData storage parent = _tiles[tokenId];
        if (parent.expansions >= MAX_EXPANSIONS) revert ExpansionLimitReached(tokenId);
        uint8 bit = uint8(1) << slot;
        if ((parent.mask6 & bit) != 0) revert SlotTaken(tokenId, slot);

        parent.mask6 |= bit;
        parent.expansions += 1;
        // `tokenId` exists, so it is at most MAX_TILES and the checked cast cannot fail.
        uint256 childId = _occupy(childTile18, SafeCast.toUint64(tokenId), BUNDLED_BIT);
        _childAt[tokenId][slot] = childId;
        emit Expanded(tokenId, slot, childId, childTile18);
        emit MetadataUpdate(tokenId);

        _mintForwardAndCheck(holder, childId);
    }

    /// @notice Fixes the ERC-6551 account implementation used by `account`. Callable once, by the owner.
    /// @dev The implementation must already have code on this chain, which guards the one-time write against a
    /// mistyped address.
    function setAccountImplementation(address implementation) external onlyOwner {
        if (_accountImplementation != address(0)) revert AccountImplementationAlreadySet();
        if (implementation == address(0) || implementation.code.length == 0) {
            revert AccountImplementationHasNoCode(implementation);
        }
        _accountImplementation = implementation;
        emit AccountImplementationSet(implementation);
    }

    /// @inheritdoc IEinTileBaseV2
    function tile(uint256 tokenId) external view returns (uint64 tileId18, uint256 parentId, uint8 mask6) {
        _requireOwned(tokenId);
        TileData storage data = _tiles[tokenId];
        return (data.tileId18, data.parentId, data.mask6);
    }

    /// @inheritdoc IEinTileBaseV2
    /// @dev The address the canonical registry's `account(implementation, 0, block.chainid, this, tokenId)` returns,
    /// computed here without calling it. Nothing is deployed: anyone can create the account through the registry.
    /// Works for ids not minted yet. Reverts until the owner has set the implementation.
    function account(uint256 tokenId) external view returns (address) {
        address implementation = _accountImplementation;
        if (implementation == address(0)) revert AccountImplementationNotSet();
        // ERC-1167 style proxy the registry deploys, followed by its immutable (salt, chainId, token, id) footer.
        bytes32 codeHash = keccak256(
            bytes.concat(
                ERC6551_PROXY_HEADER,
                bytes20(implementation),
                ERC6551_PROXY_FOOTER,
                abi.encode(ACCOUNT_SALT, block.chainid, address(this), tokenId)
            )
        );
        return Create2.computeAddress(ACCOUNT_SALT, codeHash, ERC6551_REGISTRY);
    }

    /// @notice The ERC-6551 account implementation, or zero while unset.
    function accountImplementation() external view returns (address) {
        return _accountImplementation;
    }

    /// @notice Token holding `tileId18`, or zero while the tile is free.
    function tokenOfTile(uint64 tileId18) external view returns (uint256) {
        return _tokenOfTile[tileId18];
    }

    /// @notice Child token grown from `tokenId` into `slot` by `expand`, or zero.
    function childAt(uint256 tokenId, uint8 slot) external view returns (uint256) {
        return _childAt[tokenId][slot];
    }

    /// @notice How many times `tokenId` has been expanded (at most five).
    function expansionsOf(uint256 tokenId) external view returns (uint8) {
        _requireOwned(tokenId);
        return _tiles[tokenId].expansions;
    }

    /// @notice Exact wei each `mint` and each `expand` must carry.
    function mintPrice() external view returns (uint256) {
        return _price();
    }

    /// @inheritdoc IEinTileBaseV2
    function treasury() external view returns (address) {
        return _treasuryAddress();
    }

    /// @inheritdoc IEinTileBaseV2
    function licence() external pure returns (string memory) {
        return _licenceText();
    }

    /// @dev Claims `tileId18` for the next token id and writes its record.
    function _occupy(uint64 tileId18, uint64 parentId, uint8 mask6) private returns (uint256 tokenId) {
        if (tileId18 >= MAX_TILES) revert TileOutOfRange(tileId18);
        if (_tokenOfTile[tileId18] != 0) revert TileOccupied(tileId18);
        tokenId = _minted() + 1;
        _tokenOfTile[tileId18] = tokenId;
        _tiles[tokenId] = TileData({tileId18: tileId18, parentId: parentId, mask6: mask6, expansions: 0});
    }
}
