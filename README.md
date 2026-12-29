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
- **Zero balance.** `mint` and `expand` never return with a balance. The forward sends the whole balance rather
  than `msg.value`, and it runs twice: once before the recipient's `onERC721Received` hook, so the hook sees the
  payment settled, and once after it, so ETH the hook forces in (a contract created with value that self-destructs
  to the collection credits it without running its code) leaves in the same call. A final check reverts with
  `EthLeftBehind` if anything is still there, which only the treasury itself could cause while it is being paid.
  ETH forced in between calls (the same trick, or a block reward) goes to the treasury on the next mint. There is no
  other way for ETH to leave.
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
  If the owner has verified the root, it also reverts with `PayloadMismatch` unless `to`, `p`, `packURI` and
  `correctionsURI` are exactly the verified payload.
- The `Proof` record and the pack URI are written once. No function can change them. `tokenURI` is the pack URI.
- `verifyPaper(to, p, packURI, correctionsURI)` is owner-only. For a root that is not minted yet it fixes the one
  payload, recipient included, that `mint` will accept, and emits `PaperVerified` with the full payload. It can be
  called again to replace the payload until the root is minted; `revokePaper(merkle)` withdraws it and returns the
  root to open minting. Neither can be called for a minted root, so an edition's status never changes afterwards.
  `isVerified(merkle)` says whether the owner verified the root before its mint, `verifiedPayloadOf(merkle)` gives
  the verified hash and `payloadHash(to, p, packURI, correctionsURI)` computes it (`keccak256(abi.encode(...))`,
  no signature involved).
- `setCorrectionsURI(tokenId, uri)` is owner-only and emits ERC-4906 `MetadataUpdate(tokenId)`.
  `correctionsFromOwner(tokenId)` is true when the current corrections URI was published by the owner (set with
  `setCorrectionsURI`, or part of a payload the owner verified before the mint) and false when it is only what the
  minter of an unverified root supplied.
- Extra views: `correctionsURI`, `tokenIdOf(merkle)`, `isMinted(merkle)`.

### EinTileBaseV2

- `mint(to, tileId18, parentId, mask6)` is open to anyone who pays the price. It reverts when
  `tileId18 >= 732433546689075` (`TileOutOfRange`), when the tile is taken (`TileOccupied`), when `mask6 > 0x3f`
  (`InvalidMask`), when `mask6` has bit 0 set (`BundledBitReserved`: the bundled link is written by `expand`
  alone), and when a non-zero `parentId` is not a token the caller currently holds (`NotTokenHolder`; an approved
  operator is refused, as with `expand`). A parent link made this way takes no slot, does not touch the parent and
  is never bundled.
- `expand(tokenId, slot, childTile18)` can only be called by the current holder of `tokenId` (an approved operator
  is refused), paying the price. `slot` must be 1..5 (`InvalidSlot`), its bit must be clear (`SlotTaken`), the tile
  must have fewer than five expansions (`ExpansionLimitReached`), and `childTile18` must be in range and free. It
  sets the slot bit on the parent, mints the child tile to the holder with bit 0 (bundled) set, records it in
  `childAt(tokenId, slot)` and emits `Expanded` and `MetadataUpdate(tokenId)`. It is the only way a tile gets
  bit 0, so `tile(id)` returns `(tile, parentId != 0, mask6 with bit 0)` exactly for the children a parent's holder
  grew, at most five per parent.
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
  `bytecode_hash = "none"`. Runtime sizes: `EinPaperProofNFT` about 9.6 KB, `EinTileBaseV2` about 9.5 KB.
- [`script/Deploy.s.sol`](script/Deploy.s.sol) is the same deployment as a reviewable Foundry script. Its values are
  constants; it reads no environment variable. `run()` reverts with `WrongChain` unless `block.chainid` is
  11155111, so it cannot broadcast to another network by mistake. It is tested in `test/Deploy.t.sol`, which also
  rehearses a factory-style CREATE2 deployment and the launch's size and opcode limits.

## After launch

| What | Who | Call | Value |
| --- | --- | --- | --- |
| ERC-6551 account implementation | owner, once | `EinTileBaseV2.setAccountImplementation(address)` | The PSTAccount-compatible ERC-6551 account implementation **as deployed on Sepolia**. The owner knows it from their own PSTAccount deployment. |

The brief calls this value a configurable immutable but gives no address for Sepolia, so it is written once after
deployment instead of being guessed at construction. The call reverts unless the address has code on the chain
(a guard against a mistyped address, since the write cannot be repeated), emits `AccountImplementationSet`, and
every later call reverts with `AccountImplementationAlreadySet`. Until then `account()` reverts; minting and
expanding do not depend on it.

Nothing else needs to be configured. Verifying papers is ongoing work rather than configuration:

| What | Who | Call | Value |
| --- | --- | --- | --- |
| Verify a paper before it is minted | owner, per paper | `EinPaperProofNFT.verifyPaper(to, p, packURI, correctionsURI)` | The recipient and the exact Stage-4 pack payload of a paper the House has verified. Do this before the root is public, or at least before anyone mints it. |

## Roles and operational responsibilities

**Owner (`0x293a…cef3`)** can:
- verify a paper root that is not minted yet (`verifyPaper`), replace that verification, or withdraw it
  (`revokePaper`) on `EinPaperProofNFT`. This decides which single payload and recipient can mint that root, so the
  owner can also keep a particular unminted root from being minted by verifying a payload nobody will mint. It has
  no effect on editions that exist;
- set a token's corrections URI on `EinPaperProofNFT`;
- set the account implementation on `EinTileBaseV2`, once;
- hand ownership to another address in two steps (`transferOwnership`, then `acceptOwnership` by the new owner).

The owner **cannot** mint for free, change a price, change the treasury or the royalty, move or burn anyone's
token, alter a proof record or a tile, or withdraw anything (there is nothing to withdraw). The owner role has no
pause switch, but see the treasury below: at launch it is the same address.

**Treasury (`0x293a…cef3`)** receives every mint payment and is the royalty receiver. It is fixed for good.
Because every mint and expansion pays it in the same call and reverts if that payment fails, whoever controls the
treasury address can stop all minting on both contracts by making the address refuse ETH (for an account with a
key, by delegating it to code that reverts), and can let it resume the same way. Nothing else is affected: tokens
stay transferable and no funds are held.

Things the requester should know and act on:

1. **The owner/treasury address is not a Safe on Sepolia.** Read from chain on 2026-12-29: on Sepolia the address
   has no code, so there it behaves as an ordinary account controlled by its private key. On Mainnet its code is
   an EIP-7702 delegation (`0xef0100` + `5a7fc11397e9a8ad41bf10bf13f22b0a63f96f6d`), again an account with a key
   rather than a Safe proxy. So every owner power, all mint revenue and the treasury's ability to stop minting
   (above) sit behind a single key. Before launch, confirm that whoever is meant to administer these contracts can
   sign from this address on Sepolia and accepts that, or name a real Safe as the constructor arguments. If nobody
   can sign, no paper can be verified, corrections can never be published, the account implementation can never
   be set, and ownership cannot be moved.
2. **The treasury must accept plain ETH.** If it ever becomes code that rejects a plain transfer, every mint and
   expansion reverts until it accepts again. No funds are lost, but minting stops, and the treasury cannot be
   changed.
3. **"Verified" means verified by the owner, and only where the owner acted first.** The contract cannot check a
   proof payload: there is no on-chain verifier, no signature and no server key, as the spec file requires. Minting
   is open, so a root the owner has not verified goes to the first paid mint with whatever companion fields that
   minter supplies, for good, and a mint seen in the public mempool can be copied by someone else with their own
   recipient. The contract does **not** enforce "one token per verified root" on its own. What it gives the House
   is `verifyPaper`: once the owner has verified a root, only that exact payload can be minted, to that recipient,
   by whoever pays. So the House should verify each paper before its root becomes public (the root in this brief's
   anchors is already public), and readers should treat an edition as genuine only if `isVerified(merkle)` is
   true, and its corrections as the House's only if `correctionsFromOwner(tokenId)` is true. An edition minted
   without verification can never be marked verified later; the owner can still attach a corrections URI to it.
4. **Tile geometry is not verified on-chain, and `expand` does not reject a non-neighbour.** The spec file's
   invariant 4 lists a revert "on a non-neighbour". Neither the brief nor the spec file defines which L=18 tile is
   the neighbour of a tile in a given slot, so this build cannot check it and does not claim it: `expand` accepts
   any free tile below the bound in any free slot 1..5. The contract enforces the id bound, uniqueness, the mask,
   the slot rules and the five-expansion limit; whether `childTile18` really borders the parent is for the caller
   and off-chain readers to establish. Enforcing it needs the requester's neighbour function
   `neighbour(tileId18, slot)` as plain arithmetic, and a new deployment.
5. **Tiles are first come, first served.** Any free tile can be minted by anyone, so a tile named in a pending
   `expand` can be minted first by someone watching the mempool, and that `expand` then reverts with
   `TileOccupied`. What nobody else can do is make a tile read as a child of yours: a `parentId` in `mint` must be
   the caller's own token, and the bundled bit comes only from the holder's `expand`.
6. **Royalties are advisory.** ERC-2981 reports the amount; marketplaces decide whether to pay it.
7. **Prices are fixed at deployment.** A new price means a new deployment.

## Decisions the brief left open

Each is a named constant or documented behaviour, listed here so it can be challenged.

| Decision | Choice | Why |
| --- | --- | --- |
| Tile token ids | Sequential from 1; `tokenOfTile` is the occupancy map; id 0 means "no parent" | The interface separates `tokenId` from `tileId18`, and tile 0 is a valid tile. |
| Tile supply cap | Follows from one token per tile id below `MAX_TILES = 732433546689075` | No separate counter can drift from it. |
| `mask6` validity | `mask6 <= 0x3f` | A 6-neighbour mask has six bits, which also bounds its popcount at 6. `0xfc` has popcount 6 and is refused. |
| Mask bits set at mint | Slot bits 1..5 are stored as given and are closed to `expand`; bit 0 is refused | The minter declares which neighbours are already interior. Bit 0 (bundled) is the link `expand` writes, so a tile shows it only if a parent's holder grew it, and no parent has more than five. |
| `parentId` at mint | Must be a token the caller holds | Nobody can attach a tile to someone else's. The link takes no slot and does not count as an expansion. |
| Who verifies a paper | The owner, before the mint, by fixing the payload and recipient (`verifyPaper`); unverified roots stay open | The brief asks for open minting with the payload supplied by the minter's wallet, and names the House Safe as the only authority. A hard gate (no mint without verification) was not built: it would end open minting. |
| Corrections supplied at mint | Stored, and marked by `correctionsFromOwner` | The interface passes a corrections URI to `mint`; the view tells the owner's errata from a minter's. |
| ETH forced in during a mint | Forwarded to the treasury after the recipient hook; revert if any remains | Keeps the balance at zero on return whatever the recipient does. |
| Child created by `expand` | Minted to the holder, `parentId = tokenId`, `mask6 = 0x01` (bundled) | Bit 0 is the link back to the tile it grew from; slots 1..5 remain for its own expansions. |
| Price of `expand` | The same `mintPrice` as `mint` | Each mints exactly one tile; the brief asks for the same forwarding. |
| Non-neighbour check | Not built: `slot` must be 1..5, any free tile is accepted | No adjacency function is specified anywhere in the brief or the spec file (see item 4 above). |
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
[`docs/forge-test.log`](docs/forge-test.log). There are 128 unit and fuzz tests (29 of them fuzz tests at 512
cases each) and two invariant campaigns that check fourteen invariants between them. The forge release that wrote
the log (1.5.1) lists each invariant as a test and so reports 142; releases that group a campaign into one line
report 130. Each campaign runs 48 sequences of 64 calls with `fail_on_revert = true`: handlers drive valid and
invalid calls, and every invalid call must revert with its exact error. One actor in each campaign is a contract
that forces ETH into the collection from its `onERC721Received` hook. The log ends with the two reviewer proofs
this revision is held to (six tests), run unchanged.

| Property from the brief | Where it is proved |
| --- | --- |
| (a) `tokenId == keccak256(merkle)`, duplicate Merkle root reverts | `test_mintRevertsWhenTokenIdIsNotTheMerkleHash`, `testFuzz_mintRevertsOnAnyOtherTokenId`, `testFuzz_mintSucceedsOnlyWithDerivedId`, `test_duplicateMerkleReverts*`, `testFuzz_duplicateMerkleReverts`, `invariant_tokenIdIsMerkleHashAndProofIsImmutable`, `invariant_supplyIsOnePerMerkle` |
| (b) balance is zero across all mint/expand sequences; `receive()`/`fallback()` revert | `invariant_contractHoldsNoEth`, `invariant_treasuryReceivedEveryWei` (both contracts), `test_receiveReverts`, `test_fallbackRevertsWithAndWithoutValue`, `test_receiveAndFallbackRevert`, `testFuzz_directEthIsAlwaysRefused`, `test_forcedEthIsFlushed*`, `testFuzz_anyConstructorPriceIsForwardedExactly`, `test_balanceIsZeroAfterMintToRecipientThatForcesEthIn`, `test_balanceIsZeroWhenRecipientForcesEthInDuringMintAndExpand`, `test_mintRevertsWhenTreasuryForcesEthBack`, `test_mintAndExpandRevertWhenTreasuryForcesEthBack` |
| (c) `tileId18 >= 732433546689075` reverts | `test_mintRevertsAtAndAboveTheTileBound`, `testFuzz_mintRevertsForTileAtOrAboveBound`, `test_expandRevertsForChildAtOrAboveBound`, `testFuzz_expandRevertsForChildAtOrAboveBound`, `invariant_tileIdsAreBoundedAndUniquelyOccupied` |
| (d) `mask6` popcount <= 6; taken slot, slot 0 and sixth expansion revert | `test_mintRejectsMaskWithBitsAboveSix`, `test_expandRevertsOnTakenSlot`, `test_expandRevertsOnSlotClosedAtMint`, `test_expandRejectsSlotZero`, `test_expandRejectsSlotsAboveFive`, `test_fiveExpansionsThenLimit`, `testFuzz_expandKeepsMaskWithinSixBits`, `invariant_masksStayWithinSixBitsAndFiveExpansions`, `test_mintRejectsTheBundledBit`, `testFuzz_mintRejectsAnyMaskWithTheBundledBit`, `test_mintWithParentIsForTheParentsHolderOnly`, `testFuzz_mintWithParentRejectsNonHolder`, `test_noParentHasMoreThanFiveBundledChildren`, `invariant_bundledTilesAreExactlyTheExpansionChildren` |
| (e) proof immutability; owner-only `setCorrectionsURI` emitting `MetadataUpdate` | `test_proofAndPackAreImmutableAfterMint`, `testFuzz_correctionsNeverChangeProof`, `test_ownerSetsCorrectionsURIAndEmitsMetadataUpdate`, `test_setCorrectionsURIRejectsEveryoneButTheOwner`, `testFuzz_setCorrectionsURIRejectsNonOwner`, `invariant_correctionsAndFlagsFollowTheirOnlyWriters`, `test_correctionsFromOwnerTellsWhoWroteTheCurrentValue` |
| Owner-verified roots: only the verified payload and recipient mint; unverified roots stay open and read as unverified | `test_verifiedRootCannotBeTakenByAnOutsider`, `test_unverifiedRootIsFirstComeAndReadsAsUnverified`, `test_mintRevertsWhenAnyVerifiedFieldDiffers`, `testFuzz_onlyTheVerifiedPayloadMints`, `testFuzz_unverifiedMintIsOpenAndNeverReadsAsVerified`, `test_verifyPaperIsOwnerOnlyAndAnnounced`, `testFuzz_verifyAndRevokeRejectNonOwner`, `test_verifyPaperRejectsUnusableInput`, `test_verificationCanBeReplacedUntilMintedThenIsFixed`, `test_revokePaperReturnsTheRootToOpenMinting`, `invariant_verifiedMarkersFollowTheOwner` |
| Deploy script runs on Sepolia only | `test_runRefusesEveryChainButSepolia`, `testFuzz_runRefusesOtherChains`, `test_runDeploysOnSepolia` |
| (f) `royaltyInfo` overflow-free up to `type(uint256).max` | `test_royaltyDoesNotOverflowAtMaxUint`, `testFuzz_royaltyIsExactAndOverflowFree` (both contracts), `invariant_configurationNeverChanges` |

Also covered: reentrancy from the recipient's hook and from the treasury, a treasury that refuses payment, expansion
rights moving with the token, two-step ownership, the one-time account implementation, and the ERC-6551 address.
The address computation is compared with the canonical registry's own runtime bytecode (read from Sepolia and placed
at the registry address in the test), including one answer taken from the live Sepolia registry.

Not covered by any test, because it is not built: the spec file's revert "on a non-neighbour" in `expand` (see
item 4 under [Roles and operational responsibilities](#roles-and-operational-responsibilities)). In the tests that
force ETH in from a hook or from the treasury, `vm.deal` stands in for a contract that self-destructs to the
collection; the reviewer proofs at the end of the log use the real thing.

What ran here: `forge build`, `forge test`, `forge fmt --check` and forge's built-in lint. Slither and Mythril were
not available on this machine and were not run. **Passing tests are not a security audit**; an independent review
should precede any use with real value.

## Changes after independent review

- **Zero balance on return.** The treasury forward now also runs after the recipient's ERC-721 hook, and the call
  reverts with `EthLeftBehind` if a balance remains (`src/EinNonCustodial721.sol`).
- **Tile parent links.** `EinTileBaseV2.mint` requires the caller to hold a non-zero `parentId` and refuses bit 0
  of `mask6`, so the bundled-child record is written by the holder's `expand` only and stays within five per tile.
- **Paper verification.** `verifyPaper`, `revokePaper`, `isVerified`, `verifiedPayloadOf`, `payloadHash` and
  `correctionsFromOwner` on `EinPaperProofNFT`. Minting stays open for roots the owner has not verified; a hard
  gate (no mint without verification) is a scope decision for the requester and was not built.
- **Deploy script.** `run()` refuses any chain but Sepolia.
- **Not changed.** `expand` still does not check adjacency: no neighbour function has been specified.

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
