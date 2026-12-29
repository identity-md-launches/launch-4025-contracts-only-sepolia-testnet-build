// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {EinNonCustodial721} from "./EinNonCustodial721.sol";
import {IEinPaperProofNFT} from "./interfaces/IEinPaperProofNFT.sol";

/// @title EIN Paper Proof (EINP)
/// @notice One ERC-721 edition per paper Merkle root. The token id is `uint256(keccak256(abi.encodePacked(merkle)))`,
/// the proof record and pack URI are written once at mint and never change, and errata travel beside the mint
/// through an owner-set corrections URI announced with ERC-4906 `MetadataUpdate`.
/// @dev The contract cannot tell whether a proof payload is truthful: it is supplied by the minter's wallet from
/// the Stage-4 pack, with no server key, no signature and no on-chain verifier. Minting is open, and the first paid
/// mint of a Merkle root wins it. What the contract adds is the owner's word: `verifyPaper` lets the owner (the
/// House Safe) fix, for a root that is not minted yet, the one payload (recipient, proof, pack URI, corrections
/// URI) that can be minted for it. From then on nobody can take that root with anything else, and `isVerified`
/// tells such an edition from one minted without the owner's attestation.
contract EinPaperProofNFT is EinNonCustodial721, IEinPaperProofNFT {
    mapping(uint256 tokenId => Proof proof) private _proofs;
    mapping(uint256 tokenId => string uri) private _packURIs;
    mapping(uint256 tokenId => string uri) private _correctionsURIs;

    /// @dev Hash of the mint payload the owner verified for each Merkle root; zero while the root is unverified.
    mapping(bytes32 merkle => bytes32 payloadHash) private _verifiedPayloads;

    /// @dev True once the owner has called `setCorrectionsURI` for the token.
    mapping(uint256 tokenId => bool set) private _correctionsSetByOwner;

    /// @notice The proof's Merkle root was zero.
    error ZeroMerkle();
    /// @notice `tokenId` is not the id derived from the proof's Merkle root.
    error TokenIdMismatch(uint256 tokenId, uint256 expected);
    /// @notice An edition already exists for this Merkle root.
    error MerkleAlreadyMinted(bytes32 merkle);
    /// @notice The pack URI was empty; it cannot be set later.
    error EmptyPackURI();
    /// @notice The recipient of a verification was the zero address.
    error ZeroRecipient();
    /// @notice There is no verification of this Merkle root to revoke.
    error PaperNotVerified(bytes32 merkle);
    /// @notice The recipient, proof, pack URI or corrections URI differs from what the owner verified for this root.
    error PayloadMismatch(bytes32 merkle, bytes32 payloadHash, bytes32 verifiedHash);

    /// @notice A paper proof edition was minted with its immutable record.
    event ProofMinted(uint256 indexed tokenId, address indexed to, bytes32 indexed merkle, Proof proof, string packURI);
    /// @notice The corrections URI of `tokenId` was set (at mint when non-empty, later by the owner). See
    /// `correctionsFromOwner` for who wrote the current value.
    event CorrectionsURISet(uint256 indexed tokenId, string uri);
    /// @notice The owner verified `merkle` and fixed the one payload that can be minted for it.
    event PaperVerified(
        bytes32 indexed merkle,
        address indexed to,
        bytes32 payloadHash,
        Proof proof,
        string packURI,
        string correctionsURI
    );
    /// @notice The owner withdrew the verification of `merkle` before it was minted.
    event PaperVerificationRevoked(bytes32 indexed merkle);

    /// @param owner_ Initial owner, the only caller of `verifyPaper`, `revokePaper` and `setCorrectionsURI` (the
    /// House Safe).
    /// @param treasury_ Immutable receiver of mint payments and the 2% royalty (the House Safe).
    /// @param mintPrice_ Exact wei per mint.
    constructor(address owner_, address treasury_, uint256 mintPrice_)
        EinNonCustodial721("EIN Paper Proof", "EINP", owner_, treasury_, mintPrice_)
    {}

    /// @inheritdoc IEinPaperProofNFT
    /// @dev Open to any caller that pays exactly `mintPrice()`. Reverts unless `tokenId` is the id derived from
    /// `p.merkle`, and when that Merkle root already has an edition. If the owner has verified the root, `to`, `p`
    /// and both URIs must be exactly the verified payload. The payment reaches the treasury before the call returns.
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
        _requireVerifiedPayloadIfAny(to, p, packURI_, correctionsURI_);

        _proofs[tokenId] = p;
        _packURIs[tokenId] = packURI_;
        emit ProofMinted(tokenId, to, p.merkle, p, packURI_);
        if (bytes(correctionsURI_).length != 0) {
            _correctionsURIs[tokenId] = correctionsURI_;
            emit CorrectionsURISet(tokenId, correctionsURI_);
        }

        _mintForwardAndCheck(to, tokenId);
    }

    /// @notice Verifies a paper: fixes the recipient, proof record, pack URI and mint-time corrections URI that
    /// `mint` will accept for `p.merkle`. Callable by the owner only, and only before the root is minted.
    /// @dev May be called again to replace the verified payload until the root is minted. A mint that is already
    /// in flight can still land first: it either matches what is verified at that moment or reverts.
    function verifyPaper(address to, Proof calldata p, string calldata packURI_, string calldata correctionsURI_)
        external
        onlyOwner
    {
        if (to == address(0)) revert ZeroRecipient();
        if (p.merkle == bytes32(0)) revert ZeroMerkle();
        if (_proofs[tokenIdOf(p.merkle)].merkle != bytes32(0)) revert MerkleAlreadyMinted(p.merkle);
        if (bytes(packURI_).length == 0) revert EmptyPackURI();

        bytes32 hash = payloadHash(to, p, packURI_, correctionsURI_);
        _verifiedPayloads[p.merkle] = hash;
        emit PaperVerified(p.merkle, to, hash, p, packURI_, correctionsURI_);
    }

    /// @notice Withdraws the verification of a root that has not been minted, which returns it to open minting.
    /// Callable by the owner only.
    function revokePaper(bytes32 merkle) external onlyOwner {
        if (_verifiedPayloads[merkle] == bytes32(0)) revert PaperNotVerified(merkle);
        if (_proofs[tokenIdOf(merkle)].merkle != bytes32(0)) revert MerkleAlreadyMinted(merkle);
        delete _verifiedPayloads[merkle];
        emit PaperVerificationRevoked(merkle);
    }

    /// @inheritdoc IEinPaperProofNFT
    /// @dev It cannot touch the proof record or the pack URI.
    function setCorrectionsURI(uint256 tokenId, string calldata uri) external onlyOwner {
        _requireOwned(tokenId);
        _correctionsURIs[tokenId] = uri;
        _correctionsSetByOwner[tokenId] = true;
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
    /// @dev The mint payload carries this value too, so read `correctionsFromOwner` before treating it as the
    /// owner's erratum.
    function correctionsURI(uint256 tokenId) external view returns (string memory) {
        _requireOwned(tokenId);
        return _correctionsURIs[tokenId];
    }

    /// @notice True when the current `correctionsURI(tokenId)` was published by the owner: set with
    /// `setCorrectionsURI`, or part of the payload the owner verified before the mint. False when it is only what
    /// the minter of an unverified root supplied.
    function correctionsFromOwner(uint256 tokenId) external view returns (bool) {
        _requireOwned(tokenId);
        return _correctionsSetByOwner[tokenId] || _verifiedPayloads[_proofs[tokenId].merkle] != bytes32(0);
    }

    /// @notice ERC-721 metadata URI: the immutable pack URI.
    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        return packURI(tokenId);
    }

    /// @notice True once an edition exists for `merkle`.
    function isMinted(bytes32 merkle) external view returns (bool) {
        return merkle != bytes32(0) && _proofs[tokenIdOf(merkle)].merkle != bytes32(0);
    }

    /// @notice True when the owner verified `merkle` before its mint. For a minted root this is final: the edition
    /// is exactly the verified payload if true, and was minted without the owner's attestation if false.
    function isVerified(bytes32 merkle) external view returns (bool) {
        return _verifiedPayloads[merkle] != bytes32(0);
    }

    /// @notice Hash of the payload the owner verified for `merkle` (see `payloadHash`), or zero while unverified.
    /// It stays readable after the mint.
    function verifiedPayloadOf(bytes32 merkle) external view returns (bytes32) {
        return _verifiedPayloads[merkle];
    }

    /// @notice Hash that identifies a mint payload: what `verifyPaper` stores and `mint` compares.
    function payloadHash(address to, Proof calldata p, string calldata packURI_, string calldata correctionsURI_)
        public
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(to, p, packURI_, correctionsURI_));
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

    /// @dev When the owner has verified `p.merkle`, reverts unless this is exactly the verified payload. A root the
    /// owner has not verified is open.
    function _requireVerifiedPayloadIfAny(
        address to,
        Proof calldata p,
        string calldata packURI_,
        string calldata correctionsURI_
    ) private view {
        bytes32 verified = _verifiedPayloads[p.merkle];
        if (verified == bytes32(0)) return;
        bytes32 hash = payloadHash(to, p, packURI_, correctionsURI_);
        if (hash != verified) revert PayloadMismatch(p.merkle, hash, verified);
    }
}
