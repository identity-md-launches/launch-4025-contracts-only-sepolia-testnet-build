# Contributor test additions

These tests extend the existing suites without changing application contracts, dependencies, or Foundry configuration.

| Suite | Additional properties checked |
| --- | --- |
| `AtomicCallbacks.t.sol` | Treasury failure after a prior mint; receiver rejection by wrong selector, custom error, empty revert, or panic; rollback of payments, proof records, occupancy, parent slots, supply, and callback state; retry after failure; mint/expand cross-function reentrancy with exact guard errors; zero-price mints. |
| `WalletGas.t.sol` | The supplied `WalletGas.sol` binary-search helper checks paper mint, tile mint, expand, both safe-transfer overloads, contract treasury/receiver callbacks, free mints/expansions, preexisting forced ETH, and a rejected nested mint. Return data and events must agree with the abundant-gas execution. |
| `BoundaryProperties.t.sol` | All 64 valid masks, all 192 invalid masks, all 251 invalid slots; ABI high-bit rejection; metadata storage boundaries; royalty quotient/remainder, monotonicity and rounding boundaries including `uint256.max`; failed transfers, self-transfers, and approved-operator limitations. |
| `TokenBoundAccount.t.sol` | Counterfactual account creation with the existing canonical registry bytecode fixture; reading the deployed proxy's immutable footer; registry idempotence; domain separation; account ownership after NFT transfer; prediction with absent/reverting registry code. |
| `invariant/SettlementInvariant.t.sol` | Both collections share a switchable treasury and contract receiver. An independent input-derived ledger checks settlement, callback rollback, holder balances, approvals, flags, immutable proofs, supply, occupancy (including unoccupied places), masks, expansion counts, and child links after each randomized action. |
| `invariant/GovernanceInvariant.t.sol` | Ownership proposals, replacement, cancellation, acceptance and rejection; only the current governor can publish corrections or configure accounts; exact ERC-4906 log encoding; implementation is set once even across owner changes; treasury, prices, proof and royalties remain fixed. |

The two new invariant campaigns each run **256 sequences of 96 calls**, with unexpected handler reverts failing the campaign through the existing configuration. They include deterministic handler scenarios to exercise failure, recovery, ownership handover, expansion, and transfer paths. The original paper/tile campaigns remain unchanged. Generators use bounded inputs rather than discarded fuzz cases. The new royalty, malformed-calldata, and registry fuzz tests each run 1,000 cases.

The supplied discovery references informed checks for conservation, state transitions, round trips/rounding, adversarial callbacks and access control, and ERC-721/ERC-6551 behavior. ERC-20-specific template assumptions were not applied to these NFTs. The supplied WalletGas helper is copied verbatim to `utils/WalletGas.sol`.

## Reproduce

All dependencies are already vendored. No RPC, private key, FFI, installation, or additional configuration is needed.

```sh
forge build --offline --out test/scratch/final-out --cache-path test/scratch/final-cache
FOUNDRY_FUZZ_SEED=0xdc03529f57549806b48e803fd7415e048261473bba456ca3ef6c9b6ea80d679b \
  forge test --offline --out test/scratch/final-out --cache-path test/scratch/final-cache
```

Final result with the seed above: **143 tests passed, zero failed, zero skipped**, across 11 suites (36 tests added to the original 107). Both new invariant campaigns completed all 24,576 calls with no unexpected handler reverts or discarded calls. Build and full-suite output are in `logs/forge-build.log` and `logs/forge-test.log`. Scratch contains only disposable local build artifacts and investigation material; submitted tests do not import from it.

## Reported defect and limits

`.imd-findings.json` contains a medium-severity zero-balance postcondition defect and its complete self-contained failing Foundry proof. An NFT receiver can force 1 wei into either collection during `onERC721Received`, after treasury forwarding, leaving ETH held after a successful paper mint, tile mint, or expansion. All three reproductions fail with `1 != 0`; output is in `logs/callback-balance-proof.log`. The proof accepts either successful settlement at zero or atomic rejection, so it does not prescribe one remediation. It is intentionally submitted in the finding rather than making the regular suite bless the violation. The passing invariants cover their modeled ordinary calls and callback failures; they do not establish the unconditional zero-balance claim disproved by that proof.

The account reader is a local test fixture, not the requester's deployed PSTAccount. These offline tests validate canonical registry address/bytecode interoperability, not live implementation compatibility. This bounded tests contribution does not broadcast deployments or generate Sepolia verification receipts.
