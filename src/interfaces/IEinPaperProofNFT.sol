// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// NEIN — minimal non-custodial bin: ABI for Paper-to-NFT v2.
// Interface body reproduced from NEIN-BIN-ABI-20261229.sol
// (sha256 ff2ef31b2572e5fa8efafea6d9b4b6eae54372312ebf1bd596b9f9d1e648835f).
// Design law: OpenZeppelin ERC-721 + ERC-2981 + ERC-4906 only; built-in keccak256 only (zero custom crypto);
// contracts hold NO funds (mint price forwarded to the House Safe in the same call, receive()/fallback revert);
// every proof payload is supplied at mint by the minter's wallet from the Stage-4 pack (zero server keys).
// ERC-4906 MetadataUpdate carries errata so corrections travel beside the original mint (spec section 2.3).

/// @title Paper Proof Editions
interface IEinPaperProofNFT {
    /// @notice One proof record per edition.
    struct Proof {
        bytes32 merkle; // paper_merkle_sha256  (tokenId = uint256(keccak256(merkle)))
        bytes32 lean; // lean_sha256
        bytes32 imdTx; // settled Mainnet audit txHash
        uint32 theorems; // theorem count
        uint8 axiomClass; // 0 = no nonstandard axioms
    }

    function mint(
        address to,
        uint256 tokenId,
        Proof calldata p,
        string calldata packURI,
        string calldata correctionsURI
    ) external payable;

    function proofOf(uint256 tokenId) external view returns (Proof memory);

    /// @notice ein://einh1_… + IPFS CID in the pack JSON.
    function packURI(uint256 tokenId) external view returns (string memory);

    /// @notice onlyOwner(Safe) -> MetadataUpdate(tokenId).
    function setCorrectionsURI(uint256 tokenId, string calldata uri) external;

    function mintPrice() external view returns (uint256);

    /// @notice Immutable House Safe.
    function treasury() external view returns (address);

    /// @notice "CC BY-NC 4.0; commercial licensing on application".
    function licence() external pure returns (string memory);
}
