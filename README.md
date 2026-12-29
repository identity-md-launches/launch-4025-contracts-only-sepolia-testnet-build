# EIN Paper-to-NFT v2 contracts (Sepolia build)

Two lean, non-custodial ERC-721 contracts for Ethereum Sepolia (chain id 11155111), built from the interfaces in
`NEIN-BIN-ABI-20261229.sol` (sha256 `ff2ef31b2572e5fa8efafea6d9b4b6eae54372312ebf1bd596b9f9d1e648835f`, copy in
[`docs/NEIN-BIN-ABI-20261229.sol.txt`](docs/NEIN-BIN-ABI-20261229.sol.txt)).

| Contract | Collection | What it is |
| --- | --- | --- |
| [`EinPaperProofNFT`](src/EinPaperProofNFT.sol) | `EIN Paper Proof` / `EINP` | One edition per paper Merkle root, with an immutable proof record. |
| [`EinTileBaseV2`](src/EinTileBaseV2.sol) | `EIN Tile Base v2` / `EINTB` | L=18 Earth tiles (~1 m^2) with a 6-neighbour mask and holder-driven expansion. |

Both inherit [`EinNonCustodial721`](src/EinNonCustodial721.sol), which holds what they share. There is no protocol
token, no proxy, no custom cryptography, no fund sweep and no held ETH. Solidity 0.8.26, OpenZeppelin Contracts
v5.7.0 (ERC-721, ERC-2981, ERC-4906 interface, Ownable2Step, ReentrancyGuard).

**Status: built and tested, not deployed.** This job holds no key and sends no transaction. The contracts are
deployed, and their source verified, by the launch that follows this build; the addresses and receipts come from
that step. Everything it needs is under [Deployment parameters](#deployment-parameters).

## Behaviour

### Shared by both contracts

- **Payment.** `mint` (and `expand` on tiles) require `msg.value == mintPrice()`, otherwise `WrongPayment`. The
  payment is pushed to `treasury()` inside the same call; if the treasury refuses it the whole call reverts with
  `TreasuryForwardFailed`. `receive()` and `fallback()` revert with `DirectEthRejected`.
- **Zero balance.** The contract's balance is zero after every mint and expansion. The forward sends the whole
  balance rather than `msg.value`, so ETH that was forced into the contract (a self-destructing contract or a block
  reward can credit any address) also goes to the treasury on the next mint. There is no other way for ETH to leave.
- **Royalty.** ERC-2981, 200 bps (2%) to the treasury for every token. The amount is computed with OpenZeppelin's
  full-precision `mulDiv`, so `royaltyInfo` does not overflow for any sale price up to `type(uint256).max`.
- **Licence.** `licence()` returns exactly `CC BY-NC 4.0; commercial licensing on application`.
- **Ownership.** `Ownable2Step` with the owner taken from the constructor, never from the deployer.
  `renounceOwnership` is disabled.
- **Holder flags.** `setFlags(tokenId, consent, governance)` / `flagsOf(tokenId)`: two signalling bits only the
  current holder can set. They default to false and are cleared by every transfer (invariant 6 of the spec file).
  They carry no on-chain power.
- **Supply.** `totalSupply()` starts at 0 and counts mints. Nothing can be burned.

### EinPaperProofNFT

- `mint(to, tokenId, p, packURI, correctionsURI)` is open to anyone who pays the price. It reverts unless
  `tokenId == uint256(keccak256(abi.encodePacked(p.merkle)))` (`TokenIdMismatch`), when the Merkle root already has
  an edition (`MerkleAlreadyMinted`), when the root is zero (`ZeroMerkle`) or the pack URI is empty (`EmptyPackURI`).
- The `Proof` record and the pack URI are written once. No function can change them. `tokenURI` is the pack URI.
- `setCorrectionsURI(tokenId, uri)` is owner-only and emits ERC-4906 `MetadataUpdate(tokenId)`. It is the only
  owner power in this contract.
- Extra views: `correctionsURI`, `tokenIdOf(merkle)`, `isMinted(merkle)`.

### EinTileBaseV2

- `mint(to, tileId18, parentId, mask6)` is open to anyone who pays the price. It reverts when
  `tileId18 >= 732433546689075` (`TileOutOfRange`), when the tile is taken (`TileOccupied`), when `mask6 > 0x3f`
  (`InvalidMask`), and when a non-zero `parentId` is not an existing token.
- `expand(tokenId, slot, childTile18)` can only be called by the current holder of `tokenId` (an approved operator
  is refused), paying the price. `slot` must be 1..5 (`InvalidSlot`), its bit must be clear (`SlotTaken`), the tile
  must have fewer than five expansions (`ExpansionLimitReached`), and `childTile18` must be in range and free. It
  sets the slot bit on the parent, mints the child tile to the holder with bit 0 (bundled) set, records it in
  `childAt(tokenId, slot)` and emits `Expanded` and `MetadataUpdate(tokenId)`.
- `account(tokenId)` returns the ERC-6551 token bound account address the canonical registry
  (`0x000000006551c19487814612e58FE06813775758`) gives for `(accountImplementation, salt 0, block.chainid, this,
  tokenId)`. It is computed locally and deploys nothing. It reverts with `AccountImplementationNotSet` until the
  owner sets the implementation (see [After launch](#after-launch)).
- Extra views: `mintPrice`, `tokenOfTile(tileId18)`, `childAt`, `expansionsOf`, `accountImplementation`.

## Deployment parameters

Both constructors are `(address owner_, address treasury_, uint256 mintPrice_)`: three static words, nonpayable,
no external calls.

| Contract | `owner_` | `treasury_` | `mintPrice_` |
| --- | --- | --- | --- |
| `EinPaperProofNFT` | `0x293a101c65a367263141e0f354f1c6fcd190cef3` | `0x293a101c65a367263141e0f354f1c6fcd190cef3` | `5000000000000000` (0.005 ether) |
| `EinTileBaseV2` | `0x293a101c65a367263141e0f354f1c6fcd190cef3` | `0x293a101c65a367263141e0f354f1c6fcd190cef3` | `5000000000000000` (0.005 ether) |

ABI-encoded constructor arguments (the same for both, for source verification):

```
0x000000000000000000000000293a101c65a367263141e0f354f1c6fcd190cef3000000000000000000000000293a101c65a367263141e0f354f1c6fcd190cef30000000000000000000000000000000000000000000000000011c37937e08000
```

- 0.005 ether is the example the brief gives for the paper mint price. The brief names no separate tile price, so
  the tile uses the same figure for both `mint` and `expand`. **Both prices are constructor arguments and immutable
  afterwards**: if a different price is wanted, change the argument before launch; nothing in the code depends on it.
- Compiler settings are pinned in `foundry.toml`: solc 0.8.26, EVM `cancun`, optimizer 200 runs,
  `bytecode_hash = "none"`. Runtime sizes: `EinPaperProofNFT` about 8.4 KB, `EinTileBaseV2` about 9.3 KB.
- [`script/Deploy.s.sol`](script/Deploy.s.sol) is the same deployment as a reviewable Foundry script. Its values are
  constants; it reads no environment variable. It is tested in `test/Deploy.t.sol`, which also rehearses a
  factory-style CREATE2 deployment and the launch's size and opcode limits.

## After launch

| What | Who | Call | Value |
| --- | --- | --- | --- |
| ERC-6551 account implementation | owner, once | `EinTileBaseV2.setAccountImplementation(address)` | The PSTAccount-compatible ERC-6551 account implementation **as deployed on Sepolia**. The owner knows it from their own PSTAccount deployment. |

The brief calls this value a configurable immutable but gives no address for Sepolia, so it is written once after
deployment instead of being guessed at construction. The call reverts unless the address has code on the chain
(a guard against a mistyped address, since the write cannot be repeated), emits `AccountImplementationSet`, and
every later call reverts with `AccountImplementationAlreadySet`. Until then `account()` reverts; minting and
expanding do not depend on it.

Nothing else needs to be configured.

## Roles and operational responsibilities

**Owner (`0x293a…cef3`)** can:
- set a token's corrections URI on `EinPaperProofNFT`;
- set the account implementation on `EinTileBaseV2`, once;
- hand ownership to another address in two steps (`transferOwnership`, then `acceptOwnership` by the new owner).

The owner **cannot** mint for free, change a price, change the treasury or the royalty, pause anything, move or
burn anyone's token, alter a proof record or a tile, or withdraw anything (there is nothing to withdraw).

**Treasury (`0x293a…cef3`)** receives every mint payment and is the royalty receiver. It is fixed for good.

Things the requester should know and act on:

1. **The owner/treasury address is not a Safe on Sepolia.** Read from chain on 2026-12-29: on Sepolia the address
   has no code, so there it behaves as an ordinary account controlled by its private key. On Mainnet its code is
   an EIP-7702 delegation (`0xef0100` + `5a7fc11397e9a8ad41bf10bf13f22b0a63f96f6d`), again an account with a key
   rather than a Safe proxy. Before launch, confirm that whoever is meant to administer these contracts can sign
   from this address on Sepolia. If nobody can, corrections can never be published, the account implementation can
   never be set, and ownership cannot be moved.
2. **The treasury must accept plain ETH.** If it ever becomes code that rejects a plain transfer, every mint and
   expansion reverts until it accepts again. No funds are lost, but minting stops, and the treasury cannot be
   changed.
3. **Proofs are not verified on-chain.** Anyone who pays can mint any Merkle root with any companion fields, and
   the first paid mint of a root wins it. A mint transaction seen in the public mempool can be copied by someone
   else with their own recipient. Readers should check the proof payload against the pack before trusting an
   edition; publishers who care about who holds the edition should mint privately or promptly.
4. **Tile geometry is not verified on-chain.** The contract enforces the id bound, uniqueness, the mask and the
   slot rules. It does not know which tiles border which, so whether `childTile18` is really the neighbour in
   direction `slot` is for the caller and off-chain readers to establish.
5. **A `parentId` given to `mint` is a declaration by the minter.** It must be an existing token but needs no
   consent from that token's holder and does not touch the parent. Only `expand` creates a child the parent's holder
   authorised; those are the ones listed by `childAt` and announced by `Expanded`.
6. **Royalties are advisory.** ERC-2981 reports the amount; marketplaces decide whether to pay it.
7. **Prices are fixed at deployment.** A new price means a new deployment.

## Decisions the brief left open

Each is a named constant or documented behaviour, listed here so it can be challenged.

| Decision | Choice | Why |
| --- | --- | --- |
| Tile token ids | Sequential from 1; `tokenOfTile` is the occupancy map; id 0 means "no parent" | The interface separates `tokenId` from `tileId18`, and tile 0 is a valid tile. |
| Tile supply cap | Follows from one token per tile id below `MAX_TILES = 732433546689075` | No separate counter can drift from it. |
| `mask6` validity | `mask6 <= 0x3f` | A 6-neighbour mask has six bits, which also bounds its popcount at 6. `0xfc` has popcount 6 and is refused. |
| Mask bits set at mint | Stored as given; a set slot bit is closed to `expand` | The minter declares which neighbours are already interior. |
| Child created by `expand` | Minted to the holder, `parentId = tokenId`, `mask6 = 0x01` (bundled) | Bit 0 is the link back to the tile it grew from; slots 1..5 remain for its own expansions. |
| Price of `expand` | The same `mintPrice` as `mint` | Each mints exactly one tile; the brief asks for the same forwarding. |
| Non-neighbour check | `slot` must be 1..5 | As the brief states it; no adjacency function is specified. |
| ERC-6551 salt and chain | `bytes32(0)` and `block.chainid` | The registry's conventional default; the chain is the one the collection lives on. |
| `account()` for an unminted id | Returns the address | Token bound accounts are counterfactual. |
| Consent and governance flags | Holder-set, default false, cleared on transfer, on both contracts | Invariant 6 of the spec file names them; the interfaces give them no functions, so the smallest form was built. |
| `renounceOwnership` | Disabled | Renouncing would end corrections for good; a two-step transfer remains. |
| Zero Merkle root, empty pack URI | Rejected | An edition of nothing, or one whose pack can never be supplied, is a mistake. The corrections URI may be empty. |
| `tokenURI` | Paper: the pack URI. Tiles: empty | The brief names no tile metadata URI. |
| Recipient check | Mints to a contract require `onERC721Received` | Prevents tokens stuck in contracts; runs after state is written and the payment has left. |
| Mint price of zero | Allowed | Then minting is free and any value sent is refused. |

The spec file's comment calls the `Proof` struct "one storage slot pack"; three `bytes32` fields cannot share a
slot, so the record takes four.

## Tests

```
forge build
forge test
forge fmt --check
```

Five suites, all passing with the verifier's fuzz seed
(`FOUNDRY_FUZZ_SEED=0xdc03529f57549806b48e803fd7415e048261473bba456ca3ef6c9b6ea80d679b`); the log of that run is
[`docs/forge-test.log`](docs/forge-test.log). Forge reports 107 tests: 105 unit and fuzz tests (23 of them fuzz
tests at 512 cases each) and two invariant campaigns that check twelve invariants between them. Each campaign runs
48 sequences of 64 calls with `fail_on_revert = true`: handlers drive valid and invalid calls, and every invalid
call must revert with its exact error.

| Property from the brief | Where it is proved |
| --- | --- |
| (a) `tokenId == keccak256(merkle)`, duplicate Merkle root reverts | `test_mintRevertsWhenTokenIdIsNotTheMerkleHash`, `testFuzz_mintRevertsOnAnyOtherTokenId`, `testFuzz_mintSucceedsOnlyWithDerivedId`, `test_duplicateMerkleReverts*`, `testFuzz_duplicateMerkleReverts`, `invariant_tokenIdIsMerkleHashAndProofIsImmutable`, `invariant_supplyIsOnePerMerkle` |
| (b) balance is zero across all mint/expand sequences; `receive()`/`fallback()` revert | `invariant_contractHoldsNoEth`, `invariant_treasuryReceivedEveryWei` (both contracts), `test_receiveReverts`, `test_fallbackRevertsWithAndWithoutValue`, `test_receiveAndFallbackRevert`, `testFuzz_directEthIsAlwaysRefused`, `test_forcedEthIsFlushed*`, `testFuzz_anyConstructorPriceIsForwardedExactly` |
| (c) `tileId18 >= 732433546689075` reverts | `test_mintRevertsAtAndAboveTheTileBound`, `testFuzz_mintRevertsForTileAtOrAboveBound`, `test_expandRevertsForChildAtOrAboveBound`, `testFuzz_expandRevertsForChildAtOrAboveBound`, `invariant_tileIdsAreBoundedAndUniquelyOccupied` |
| (d) `mask6` popcount <= 6; taken slot, slot 0 and sixth expansion revert | `test_mintRejectsMaskWithBitsAboveSix`, `test_expandRevertsOnTakenSlot`, `test_expandRevertsOnSlotClosedAtMint`, `test_expandRejectsSlotZero`, `test_expandRejectsSlotsAboveFive`, `test_fiveExpansionsThenLimit`, `testFuzz_expandKeepsMaskWithinSixBits`, `invariant_masksStayWithinSixBitsAndFiveExpansions` |
| (e) proof immutability; owner-only `setCorrectionsURI` emitting `MetadataUpdate` | `test_proofAndPackAreImmutableAfterMint`, `testFuzz_correctionsNeverChangeProof`, `test_ownerSetsCorrectionsURIAndEmitsMetadataUpdate`, `test_setCorrectionsURIRejectsEveryoneButTheOwner`, `testFuzz_setCorrectionsURIRejectsNonOwner`, `invariant_correctionsAndFlagsFollowTheirOnlyWriters` |
| (f) `royaltyInfo` overflow-free up to `type(uint256).max` | `test_royaltyDoesNotOverflowAtMaxUint`, `testFuzz_royaltyIsExactAndOverflowFree` (both contracts), `invariant_configurationNeverChanges` |

Also covered: reentrancy from the recipient's hook and from the treasury, a treasury that refuses payment, expansion
rights moving with the token, two-step ownership, the one-time account implementation, and the ERC-6551 address.
The address computation is compared with the canonical registry's own runtime bytecode (read from Sepolia and placed
at the registry address in the test), including one answer taken from the live Sepolia registry.

What ran here: `forge build`, `forge test`, `forge fmt --check` and forge's built-in lint. Slither and Mythril were
not available on this machine and were not run. **Passing tests are not a security audit**; an independent review
should precede any use with real value.

## Layout

```
src/EinNonCustodial721.sol          shared base: payment forwarding, royalty, ownership, flags
src/EinPaperProofNFT.sol            paper proof editions
src/EinTileBaseV2.sol               L=18 tiles
src/interfaces/                     the two interfaces from the spec file
script/Deploy.s.sol                 deployment with constant parameters
test/                               unit, fuzz and invariant tests
lib/openzeppelin-contracts/         OpenZeppelin Contracts v5.7.0 (contracts/ only, mocks removed), MIT
lib/forge-std/                      forge-std v1.18.0 (src/ only), MIT or Apache-2.0
docs/                               spec file copy and test log
```

Dependencies are vendored as ordinary files from the upstream release tarballs (no submodules), so the project builds
with no network.
