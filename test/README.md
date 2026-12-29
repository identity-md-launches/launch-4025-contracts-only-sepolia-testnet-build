# Contributor test additions

These tests extend the existing suites without changing application contracts, dependencies, or Foundry configuration.

| Suite | Additional properties checked |
| --- | --- |
| `AtomicCallbacks.t.sol` | Treasury failure after a prior mint; receiver rejection by wrong selector, custom error, empty revert, or panic; rollback of payments, proof records, occupancy, parent slots, supply, and callback state; retry after failure; mint/expand cross-function reentrancy with exact guard errors; zero-price mints. |
| `WalletGas.t.sol` | The supplied `WalletGas.sol` binary-search helper checks paper mint, tile mint, expand, both safe-transfer overloads, contract treasury/receiver callbacks, free mints/expansions, preexisting forced ETH, ETH forced in from the receiver hook, owner-verified mints, and a rejected nested mint. Return data and events must agree with the abundant-gas execution. |
| `BoundaryProperties.t.sol` | All 32 mintable masks, the 32 masks refused for carrying the reserved bundled bit, all 192 masks above six bits, all 251 invalid slots; ABI high-bit rejection; metadata storage boundaries; royalty quotient/remainder, monotonicity and rounding boundaries including `uint256.max`; failed transfers, self-transfers, and approved-operator limitations. |
| `TokenBoundAccount.t.sol` | Counterfactual account creation with the existing canonical registry bytecode fixture; reading the deployed proxy's immutable footer; registry idempotence; domain separation; account ownership after NFT transfer; prediction with absent/reverting registry code. |
| `invariant/SettlementInvariant.t.sol` | Both collections share a switchable treasury and contract receiver. ETH is forced in between mints and from inside the hook with a real SELFDESTRUCT; declared parents are minted by holders and strangers. An independent input-derived ledger checks settlement, callback rollback, holder balances, approvals, flags, immutable proofs, supply, occupancy (including unoccupied places), masks, expansion counts, and child links after each randomized action. |
| `invariant/GovernanceInvariant.t.sol` | Ownership proposals, replacement, cancellation, acceptance and rejection; only the current governor can publish corrections or configure accounts; exact ERC-4906 log encoding; implementation is set once even across owner changes; papers are verified, replaced, revoked and minted while governance moves, and a root's verification is frozen by its mint; treasury, prices, proof and royalties remain fixed. |
| `ForcedEther.t.sol` | Regression for the zero-balance defect reported against the first build: ETH forced in by the recipient's hook leaves in the same call on every entry point, free or paid; a treasury that refuses it, or forces ETH back, undoes the whole call. |
| `VerifiedPayload.t.sol` | Bytes cannot move between the pack and corrections URIs of a verified payload; dirty high bits in proof words are refused; a failed delivery keeps the verification and does not open the root; an owner that receives the mint cannot rewrite its status from inside the hook. |

The two new invariant campaigns each run **256 sequences of 96 calls**, with unexpected handler reverts failing the campaign through the existing configuration. They include deterministic handler scenarios to exercise failure, recovery, ownership handover, expansion, and transfer paths. The original paper/tile campaigns remain unchanged. Generators use bounded inputs rather than discarded fuzz cases. The new royalty, malformed-calldata, and registry fuzz tests each run 1,000 cases.

The supplied discovery references informed checks for conservation, state transitions, round trips/rounding, adversarial callbacks and access control, and ERC-721/ERC-6551 behavior. ERC-20-specific template assumptions were not applied to these NFTs. The supplied WalletGas helper is copied verbatim to `utils/WalletGas.sol`.

## Reproduce

All dependencies are already vendored. No RPC, private key, FFI, installation, or additional configuration is needed.

```sh
forge build --offline --out test/scratch/final-out --cache-path test/scratch/final-cache
FOUNDRY_FUZZ_SEED=0xdc03529f57549806b48e803fd7415e048261473bba456ca3ef6c9b6ea80d679b \
  forge test --offline --out test/scratch/final-out --cache-path test/scratch/final-cache
```

Final result with the seed above: **180 tests passed, zero failed, zero skipped**, across 13 suites. Both campaigns above completed 24,576 calls each with no unexpected handler reverts or discarded calls. Output is in `logs/forge-build.log` and `logs/forge-test.log`.

The suites were also run against 14 single-change mutants of `src/` in a throwaway copy (second push removed, final balance check removed, payment failure ignored, verification checks and owner checks removed, payload hashed without lengths, bundled bit or foreign parent accepted, and so on). Every mutant failed at least one test.

## Changes in this revision

- The forced-ETH defect reported in the first round is fixed in `src/EinNonCustodial721.sol`. Its proof is now the passing regression suite `ForcedEther.t.sol`, and the old failing-proof log is gone.
- Eight tests used bit 0 of `mask6` in a direct mint, which the contract now reserves for `expand`. They mint with free masks and assert the refusal instead.

## Reported gap and limits

- `expand` accepts a child tile that is not a neighbour. Invariant 4 of the pinned spec file asks for a revert "on a non-neighbour", but neither it nor the brief defines the neighbour function. It is reported in `.imd-findings.json`. No test here asserts that accepting such a tile is correct; child tiles in these tests are arbitrary free ids.
- ETH forced into a collection outside a mint or expansion (including from a `safeTransferFrom` hook) stays until the next mint or expansion forwards it. The settlement campaign checks that exactly that amount rests there and that every successful mint or expansion ends at zero.
- The account reader is a local test fixture, not the requester's deployed PSTAccount. These offline tests validate canonical registry address and bytecode interoperability, not live implementation compatibility. This contribution does not broadcast deployments or produce Sepolia verification receipts.
