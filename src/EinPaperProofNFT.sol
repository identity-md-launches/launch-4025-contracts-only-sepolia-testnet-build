// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {EinNonCustodial721} from "./EinNonCustodial721.sol";
import {IEinPaperProofNFT} from "./interfaces/IEinPaperProofNFT.sol";

/// @title EIN Paper Proof (EINP)
/// @notice One ERC-721 edition per paper Merkle root. The token id is `uint256(keccak256(abi.encodePacked(merkle)))`,
/// the proof record and pack URI are written once at mint and never change, and errata travel beside the mint
/// through an owner-set corrections URI announced with ERC-4906 `MetadataUpdate`.
/// @dev The contract cannot tell whether a proof payload is truthful: it is supplied by the minter's wallet from
/// the Stage-4 pack, with no server key and no on-chain verifier. The first paid mint of a Merkle root wins it.
contract EinPaperProofNFT is EinNonCustodial721, IEinPaperProofNFT {
    mapping(uint256 tokenId => Proof proof) private _proofs;
    mapping(uint256 tokenId => string uri) private _packURIs;
    mapping(uint256 tokenId => string uri) private _correctionsURIs;

    /// @notice The proof's Merkle root was zero.
    error ZeroMerkle();
    /// @notice `tokenId` is not the id derived from the proof's Merkle root.
    error TokenIdMismatch(uint256 tokenId, uint256 expected);
    /// @notice An edition already exists for this Merkle root.
    error MerkleAlreadyMinted(bytes32 merkle);
    /// @notice The pack URI was empty; it cannot be set later.
    error EmptyPackURI();

    /// @notice A paper proof edition was minted with its immutable record.
    event ProofMinted(uint256 indexed tokenId, address indexed to, bytes32 indexed merkle, Proof proof, string packURI);
    /// @notice The corrections URI of `tokenId` was set (at mint when non-empty, later by the owner).
    event CorrectionsURISet(uint256 indexed tokenId, string uri);

    /// @param owner_ Initial owner, the only caller of `setCorrectionsURI` (the House Safe).
    /// @param treasury_ Immutable receiver of mint payments and the 2% royalty (the House Safe).
    /// @param mintPrice_ Exact wei per mint.
    constructor(address owner_, address treasury_, uint256 mintPrice_)
        EinNonCustodial721("EIN Paper Proof", "EINP", owner_, treasury_, mintPrice_)
    {}

    /// @inheritdoc IEinPaperProofNFT
    /// @dev Open to any caller that pays exactly `mintPrice()`. Reverts unless `tokenId` is the id derived from
    /// `p.merkle`, and when that Merkle root already has an edition. The payment reaches the treasury before the
    /// call returns.
    function mint(
        address to,
        uint256 tokenId,
        Proof calldata p,
        string calldata packURI_,
        string calldata correctionsURI_
    ) external payable nonReentrant {
        _requireExactPayment();
        if (p.merkle == bytes32(0)) revert ZeroMerkle();
        uint256 expected = tokenIdOf(p.merkle);
        if (tokenId != expected) revert TokenIdMismatch(tokenId, expected);
        if (_proofs[tokenId].merkle != bytes32(0)) revert MerkleAlreadyMinted(p.merkle);
        if (bytes(packURI_).length == 0) revert EmptyPackURI();

        _proofs[tokenId] = p;
        _packURIs[tokenId] = packURI_;
        emit ProofMinted(tokenId, to, p.merkle, p, packURI_);
        if (bytes(correctionsURI_).length != 0) {
            _correctionsURIs[tokenId] = correctionsURI_;
            emit CorrectionsURISet(tokenId, correctionsURI_);
        }

        _mintForwardAndCheck(to, tokenId);
    }

    /// @inheritdoc IEinPaperProofNFT
    /// @dev The only owner power in this contract. It cannot touch the proof record or the pack URI.
    function setCorrectionsURI(uint256 tokenId, string calldata uri) external onlyOwner {
        _requireOwned(tokenId);
        _correctionsURIs[tokenId] = uri;
        emit CorrectionsURISet(tokenId, uri);
        emit MetadataUpdate(tokenId);
    }

    /// @inheritdoc IEinPaperProofNFT
    function proofOf(uint256 tokenId) external view returns (Proof memory) {
        _requireOwned(tokenId);
        return _proofs[tokenId];
    }

    /// @inheritdoc IEinPaperProofNFT
    function packURI(uint256 tokenId) public view returns (string memory) {
        _requireOwned(tokenId);
        return _packURIs[tokenId];
    }

    /// @notice Errata URI of `tokenId`; empty until one is supplied at mint or set by the owner.
    function correctionsURI(uint256 tokenId) external view returns (string memory) {
        _requireOwned(tokenId);
        return _correctionsURIs[tokenId];
    }

    /// @notice ERC-721 metadata URI: the immutable pack URI.
    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        return packURI(tokenId);
    }

    /// @notice True once an edition exists for `merkle`.
    function isMinted(bytes32 merkle) external view returns (bool) {
        return merkle != bytes32(0) && _proofs[tokenIdOf(merkle)].merkle != bytes32(0);
    }

    /// @notice The only token id under which `merkle` can be minted.
    function tokenIdOf(bytes32 merkle) public pure returns (uint256) {
        return uint256(keccak256(abi.encodePacked(merkle)));
    }

    /// @inheritdoc IEinPaperProofNFT
    function mintPrice() external view returns (uint256) {
        return _price();
    }

    /// @inheritdoc IEinPaperProofNFT
    function treasury() external view returns (address) {
        return _treasuryAddress();
    }

    /// @inheritdoc IEinPaperProofNFT
    function licence() external pure returns (string memory) {
        return _licenceText();
    }
}
