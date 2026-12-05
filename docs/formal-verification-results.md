# Formal verification summary

## Router Diamond — December 4, 2026, Genesis roles

Both provers ran on commit `fc8639d08fae384066da8c8cca6245d0aa595989`. Solidity 0.8.38+commit.1835d247, Cancun,
optimizer 200 runs, via IR disabled, metadata hash `ipfs` with CBOR. Halmos 0.3.3 and certora-cli 8.18.0 ran on a
dedicated verification host with Foundry 1.7.1, the toolchain CI pins. Foundry 1.7.1 and 1.9.0 builds produce
identical runtime bytecode for every release contract:

| Contract | Runtime code hash |
|---|---|
| `OperatorFeeRouterDiamond` | `0xfe09edd5a4d21c5bcaa4f566857dd7bc69cc6d61e7d4ffcd64afc2592578c599` |
| `OperatorFeeRouterInit` | `0xbfb391aa9673d06a68cf1f520aaa48b70c216e3734b8364906eefec6089f1711` |
| `DiamondCutFacet` | `0xf68aa5d9e146e872b1749a0cdfe35077802f1c542bb4fe68ca73ef1131522777` |
| `DiamondLoupeFacet` | `0xc7af3827dd5a8a7ded53fa5d68d1e9a6d40e6fed9523c6bc7bcf8d6c39346f44` |
| `GovernanceFacet` | `0x73ff04c337d9be551766f0bc7ed4461325b1e60ee9e7fef4bd2195b8a3e16295` |
| `RewardAssetFacet` | `0x581779f859f85df3864f39bd17ac9baf5cc9b8b3c30142672210ee0224547c54` |
| `RewardDepositFacet` | `0x3c18a2dc79c42f02e1286f21a0e30d37adeb7ce097937fda83fc0d9f25ba165c` |
| `OperatorFacet` | `0x62efb98471cc98bec069ad0045a1f14d532331853c3cc1b9f314e3415fda8c6c` |
| `RouterViewFacet` | `0x9f14c4bc30ab2481c0fe46bc7f670e12bb19e384268ff96908373e6b4c39b109` |
| `GenesisFacet` | `0x01a1fb775cf9f4cc1a2253e5ac8f0405a22843d15363295afb338198f31c5528` |

### What changed since the finalization safeguards

- The router is the activation registry's consumer and the fee receiver's distributor. The new `GenesisFacet` records
  transfers in the router's own storage, collects and splits pool fees, and books and migrates credit recovery.
- Registration validity reads the router's transfer record instead of the Statics Diamond, and registration requires
  the router to be the registry's active consumer.
- Registrations, weight upgrades and Operator-share changes collect pool fees first.
- The initializer reads the registry, vault, STATICS and numeraire from the collection and fee receiver.

### Halmos

The guarded runner passed all 46 properties and exited successfully with no incomplete-proof warnings: the 32 V1
properties plus 14 Router Diamond properties. The Diamond setup now installs `GenesisFacet` and has the router accept
the consumer role. Three properties changed with it:

- `check_RegistrationRequiresTracking`: registration succeeds exactly when the router is the registry's active consumer
  (4 paths);
- `check_ValidityPredicate`: every combination of sale, round trip, activation, multiplier override and the consumer
  role moving away before the transfers gives the expected status (86 paths);
- `check_StaleRegistrationIsNeverPaid`: under the same events, a claim pays only the current owner-registrant, or
  nothing (37 paths).

`check_ClaimsSurviveTrackingOutage` now clears or moves the consumer role, and claims still pay in full (3 paths). The
other 10 Diamond properties passed unchanged.

### Certora

`RouterDiamondMath.conf` verified its 3 rules. `RouterDiamondAccounting.conf` verified 10 properties: the 9 from the
finalization safeguards, plus `harvestSplitsExactly`. The harness now includes `GenesisFacet`, so the parametric rules
range over 24 non-view entry points, 8 of them new:

- `solvency`, `conservation` and `assetListIsLive`: the induction base and all 24 entry points;
- `indexNeverDecreases` and `onlyAuthorityChangesConfiguration`: all 24, the latter now also covering the treasury and
  Operator share;
- `finalizationIsPermanent`: 23, with `finalize()` excluded as before.

`harvestSplitsExactly` proves that a harvest indexes at most the Operator share of what the fee receiver pays, sends
exactly the rest to the treasury, and leaves no unaccounted STATICS in the router. Each result was SUCCESS, neither
job timed out, and every sanity check found a reachable path, so no rule is vacuous.

### Bounds and limits

- The loop bound of 4 and the limit of two registered assets from the review fixes still apply.
- The fee receiver is abstract. Its calls return any value and change nothing, except that a fee claim moves exactly
  the attributed amount, an arbitrary value per asset, from the fee receiver to the router. Harvesting has no effect
  in the model. The live fee receiver's behaviour is covered by the fork tests.
- The registry handoff and a successor distributor's callback are summarized as returning without side effects.
- `syncMovesNoValue` assumes no fees are attributed to the router; with fees attributed, an upgrade collects them, which
  `harvestSplitsExactly` covers. `harvestSplitsExactly` assumes STATICS is the linked token, the numeraire is another
  token, and the treasury, fee receiver and router are distinct.
- Who may call the recovery entry points is checked by unit and fork tests. The proofs treat the active and pending
  distributor as arbitrary, so solvency and conservation hold whoever calls them.
- A facet that writes the Diamond's storage directly remains outside every proof, as before.

## Router Diamond — December 3, 2026, finalization safeguards

Both provers ran on commit `5ea5cee0f8f9699cbabfe00caa2bd25c455488a6`. Solidity 0.8.38+commit.1835d247, Cancun,
optimizer 200 runs, via IR disabled, metadata hash `ipfs` with CBOR. Halmos 0.3.3 and certora-cli 8.18.0 ran on a
dedicated verification host with Foundry 1.7.1, the toolchain CI pins. Foundry 1.7.1 and 1.9.0 builds produce
identical runtime bytecode for every release contract:

| Contract | Runtime code hash |
|---|---|
| `OperatorFeeRouterDiamond` | `0x8b02f5784a2616ec1094237ed248bc350b10c47f7c28f9d0008c51e10d924eb2` |
| `OperatorFeeRouterInit` | `0x0fc25f0cf2006b26a34d69214c865922381d00337732025c0bb37eee312f0035` |
| `DiamondCutFacet` | `0x5507d2804f75680bedfba10fac873d48c30a35e6f305f33c8b7ad2a5c2d6e607` |
| `DiamondLoupeFacet` | `0xb6532d0a091d42fbe2459cb74f21ab4ca16771eced8353eb82fe392a984dfd0d` |
| `GovernanceFacet` | `0xf8fabe2dada4810bf3887979fb042b5d642f834037454261ea6a322c5aad3fbc` |
| `RewardAssetFacet` | `0x45286bb6f95921746c485d78dd7770fb379dc7906bf2487fb793173c033c558e` |
| `RewardDepositFacet` | `0xb8bb57a436878f2e9e082aee13da1528f76ea265ddc307f0d909bef32eb39537` |
| `OperatorFacet` | `0x48a1f12fc5be9d77257570c02ac1fc713fea13701b95041d42e6dde0e27dddbc` |
| `RouterViewFacet` | `0x8412d9c30346ccbc58a495690946e01f1d80e254345b53ee8938bd155d4789d3` |

Every hash changed because each contract imports the changed cut library or error interface, whose sources are part
of the embedded metadata.

### What changed since the review fixes

- Cuts can replace but never remove `diamondCut` or `finalize`, as already for the loupe and ERC-165.
- The finalization latch is checked in `LibDiamond.diamondCut` instead of `DiamondCutFacet`, so a facet that calls
  the cut library cannot change routing after finalization.
- The manifest finalizer gained a read-only check to run before `finalize()`. It is deployment tooling and is
  covered by its test suite and an Anvil rehearsal, not by these proofs.

### Halmos

The guarded runner passed all 46 properties and exited successfully with no incomplete-proof warnings: the 32 V1
properties plus 14 Router Diamond properties, under the setup and loop bound described for the review fixes below.
Two Diamond properties are new or extended:

- `check_RemovalKeepsRequiredSelectors`: whatever selector is removed, the five loupe selectors, `diamondCut` and
  `finalize` stay routed, and removing one of them reverts (56 paths);
- `check_FinalizationStopsCutsThroughTheLibrary`: after finalization, a facet installed beforehand that calls the cut
  library directly reverts for any facet address, selector and action (8 paths).

The other 12 Diamond properties passed unchanged.

### Certora

`RouterDiamondMath.conf` verified its 3 rules and `RouterDiamondAccounting.conf` its 9 properties, the same 12 as
for the review fixes below. Each rule's result was SUCCESS, nothing timed out, and every sanity check found a
reachable path, so no rule is vacuous. The accounting harness omits the cut and loupe facets, so the cut-library
change does not reach it; the run confirms that the shared libraries still verify at this commit.

### Bounds and limits

The bounds below for the review fixes still apply. The latch property covers facets that go through
`LibDiamond.diamondCut`. A facet that writes the Diamond's storage directly is outside every proof and every onchain
check; the read-only check before `finalize()` and the review of each cut during the 24-hour timelock window address
it.

## Router Diamond — December 3, 2026, review fixes

Halmos ran on commit `ed005910e5b1b058cb3c2ca75c2c79cdec662801` and Certora on commit
`5c9d3ef466785609f9640d8200dbb161082fb117`. The two commits differ only in `test/formal/RouterDiamond.halmos.t.sol`;
contracts, Certora harnesses, specs and configurations are identical. Solidity 0.8.38+commit.1835d247, Cancun, optimizer
200 runs, via IR disabled, metadata hash `ipfs` with CBOR. Halmos 0.3.3 and certora-cli 8.18.0 ran on a dedicated
verification host with Foundry 1.7.1, the toolchain CI pins. Foundry 1.7.1 and 1.9.0 builds produce identical runtime
bytecode for every release contract:

| Contract | Runtime code hash |
|---|---|
| `OperatorFeeRouterDiamond` | `0x30f73ea0db6a55c7f87783e3464321117de8c18dcef9238453d7f423ac22e734` |
| `OperatorFeeRouterInit` | `0xba8da1f333e23b2d0011dcd5aa012a62fe09edf6bc1025ae6a636f6b43f32493` |
| `DiamondCutFacet` | `0x3c685283822c5c2780565fd9ed82acd36523eeb992bda7b9631f5b4bc6eb39ca` |
| `DiamondLoupeFacet` | `0x9bac549e9db6cce0e89be92666aa1b53043d2394f418c947bcefbd29fcd14f5a` |
| `GovernanceFacet` | `0x6b6d826aaf2da71ccd1d9bc38c008b3ba6903718aa8744262d0f287599b0b1ca` |
| `RewardAssetFacet` | `0x5ed0a63498a708dfeb820ce73d91df76ffc1838d876eef8c4efdaa0436887974` |
| `RewardDepositFacet` | `0xb2cbfd5161ff09d550a060cd553f22da84736eb06c0cf3e2801f6dfd75777310` |
| `OperatorFacet` | `0x7f24c07e51d3097221ee585ca2fa68faab756c068f7e848e0282fecaccdf1985` |
| `RouterViewFacet` | `0x07ad22bde6d23d219a569fe02e9bbad3c455bdff4b9188666cc27fb0761d3f85` |

### What changed since December 2

- Statics reads copy at most two words of the response.
- `eligibleAt` reports zero whenever registration is closed, including after a consumer switch.
- Batch registration forfeits every stale entry before it creates any registration.
- Cuts reject the Diamond's own address as a facet and never remove a loupe or ERC-165 selector.
- `addRewards` updates the index and liability before pulling tokens.

### Halmos

The guarded runner passed all 45 properties and exited successfully with no incomplete-proof warnings: the 32 V1
timelock, synchronization and lifecycle properties, plus 13 Router Diamond properties in
`test/formal/RouterDiamond.halmos.t.sol`. The Diamond properties run the deployed facet set behind the real Diamond
proxy, against mock Statics contracts with one registered Operator and one reward asset (loop bound 4):

- only the authority can cut;
- no cut, for any selector, routes a selector to the Diamond itself;
- whatever selector is removed, every loupe selector stays routed, and removing one reverts;
- after `finalize()` every cut and a second finalization revert;
- finalization changes nothing but the latch;
- renouncing authority requires finalization;
- only the current owner can register;
- registration succeeds exactly when maturity has elapsed;
- vault inventory never registers;
- registration requires both an active Statics consumer and a working transfer view;
- the validity predicate matches owner, nonce and multiplier across every combination of sale, round trip,
  activation, multiplier override and tracking outage;
- a stale registration is never paid;
- claims survive a tracking outage.

### Certora

`certora/conf/RouterDiamondMath.conf` verified 3 rules: settlement reconstructs its input exactly with a normalized
remainder, settlement results fit the packed 128-bit fields within the liability bound, and carried-remainder
addition is exact and normalized. The index arithmetic is V1's unchanged `LibIndexMath`, covered by `IndexMath.spec`.

`certora/conf/RouterDiamondAccounting.conf` verified 9 properties over a harness that combines the five accounting
facets on the Diamond's namespaced storage, with two linked exact-transfer tokens:

- `assetListIsLive`: every listed asset is registered, not expired and listed once;
- `conservation`: per asset, liability equals added minus claimed minus expired, and an expired asset owes nothing
  and holds no forfeiture;
- `solvency`: the router's token balance covers that token's liability;
- `indexNeverDecreases`;
- `syncMovesNoValue`: syncing, including forfeiture, changes no liability, total or balance;
- `depositLeavesRegistrationsUntouched`;
- `onlyTheRegisteredOwnerExtractsClaims`;
- `onlyAuthorityChangesConfiguration`;
- `finalizationIsPermanent`.

No rule was violated or timed out. Every Statics and registry read (owner, multiplier, transfer state, tracking
status) and the proposer lookup are summarized as unconstrained, so these properties hold for any answer those
contracts could give. Every sanity check found a reachable path, so no rule is vacuous. `finalize()` is excluded from
the permanence rule because on a finalized router it always reverts; Halmos covers that case. The deposit
reordering is inside the verified `conservation`, `solvency` and `depositLeavesRegistrationsUntouched` properties.

### Bounds and limits

- Invariants and parametric rules assume at most two listed assets in the pre-state (three after one registration)
  and exclude the batch entry points, which repeat the single-Operator paths over caller-sized arrays. Batch
  registration ordering is covered by Foundry tests.
- The accounting harness omits the cut and loupe facets, which hold no accounting state; Halmos covers the cut
  boundary through the real Diamond.
- Halmos 0.3.3 reads the initializer's `bytes4`-keyed ERC-165 entries as zero, so the ERC-165 flags are asserted by
  Foundry tests rather than Halmos.
- Aggregate entitlement bounds (the sum of every Operator's entitlement never exceeds the liability) are covered by
  the Foundry invariant suite, not by these proofs.
- None of this binds deployment arguments or live-chain behavior. Generated proof outputs remain private.

## Router Diamond — December 2, 2026

Both provers ran on commit `5cffd01259479cd7bc2e30c4bcd5c8991ae07569`. Solidity 0.8.38+commit.1835d247, Cancun,
optimizer 200 runs, via IR disabled, metadata hash `ipfs` with CBOR. Halmos 0.3.3 and certora-cli 8.18.0 ran on a
dedicated verification host with Foundry 1.7.1, the toolchain CI pins. Foundry 1.7.1 and 1.9.0 builds produce
identical runtime bytecode for every release contract:

| Contract | Runtime code hash |
|---|---|
| `OperatorFeeRouterDiamond` | `0x5f71fcaf21d71da32b7950bf5bf8889ac09d3b7580f7322c58d3827c245677d3` |
| `OperatorFeeRouterInit` | `0x6370e36b10b546c1ededff30c51602e85127934fa69261d0f0684e6d2599bbed` |
| `DiamondCutFacet` | `0x2d6ffe94a5ed3b30c9ee06f7c409e86d1604f2056f958cc24b8e2f6a2e8eb224` |
| `DiamondLoupeFacet` | `0x885c57ce8ebc6b4e15185bf8a3321412e0ba901c1bca668024728de0445d8959` |
| `GovernanceFacet` | `0xf8a819af4abb71b0fc5d41dd37067f1ea011b5707df81fb17e60743a293c33bc` |
| `RewardAssetFacet` | `0x4231bc24ec836a5ed1896a21a6e095854331b3450fd7193c357c97f2648338b3` |
| `RewardDepositFacet` | `0xd706929984e0f2b1c0c7117e51fd262e43cc0932079e8413331473437d3f323f` |
| `OperatorFacet` | `0xd2cc87b30b24ba6b56fc4088aa220c07891bfe6cfc5ca13d1250c9ae16b6807c` |
| `RouterViewFacet` | `0x3418c079f407230b43369f14a887cc396fbce8560de2b47f77dbf889e793a86c` |

### Halmos

The guarded runner passed all 43 properties and exited successfully with no incomplete-proof warnings: the 32 V1
timelock, synchronization and lifecycle properties, plus 11 Router Diamond properties in
`test/formal/RouterDiamond.halmos.t.sol`. The Diamond properties run the deployed facet set behind the real Diamond
proxy, against mock Statics contracts with one registered Operator and one reward asset (loop bound 4):

- only the authority can cut;
- after `finalize()` every cut and a second finalization revert;
- finalization changes nothing but the latch;
- renouncing authority requires finalization;
- only the current owner can register;
- registration succeeds exactly when maturity has elapsed;
- vault inventory never registers;
- registration requires both an active Statics consumer and a working transfer view;
- the validity predicate matches owner, nonce and multiplier across every combination of sale, round trip,
  activation, multiplier override and tracking outage;
- a stale registration is never paid;
- claims survive a tracking outage.

### Certora

`certora/conf/RouterDiamondMath.conf` verified 3 rules: settlement reconstructs its input exactly with a normalized
remainder, settlement results fit the packed 128-bit fields within the liability bound, and carried-remainder
addition is exact and normalized. The index arithmetic is V1's unchanged `LibIndexMath`, covered by `IndexMath.spec`.

`certora/conf/RouterDiamondAccounting.conf` verified 9 properties over a harness that combines the five accounting
facets on the Diamond's namespaced storage, with two linked exact-transfer tokens:

- `assetListIsLive`: every listed asset is registered, not expired and listed once;
- `conservation`: per asset, liability equals added minus claimed minus expired, and an expired asset owes nothing
  and holds no forfeiture;
- `solvency`: the router's token balance covers that token's liability;
- `indexNeverDecreases`;
- `syncMovesNoValue`: syncing, including forfeiture, changes no liability, total or balance;
- `depositLeavesRegistrationsUntouched`;
- `onlyTheRegisteredOwnerExtractsClaims`;
- `onlyAuthorityChangesConfiguration`;
- `finalizationIsPermanent`.

Every Statics and registry read (owner, multiplier, transfer state, tracking status) and the proposer lookup are
summarized as unconstrained, so these properties hold for any answer those contracts could give. Basic sanity checks
found no vacuous rule. `finalize()` is excluded from the permanence rule because on a finalized router it always
reverts; Halmos covers that case.

### Bounds and limits

- Invariants and parametric rules assume at most two listed assets in the pre-state (three after one registration)
  and exclude the batch entry points, which repeat the single-Operator paths over caller-sized arrays.
- The accounting harness omits the cut and loupe facets, which hold no accounting state; Halmos covers the cut
  boundary through the real Diamond.
- Aggregate entitlement bounds (the sum of every Operator's entitlement never exceeds the liability) are covered by
  the Foundry invariant suite, not by these proofs.
- None of this binds deployment arguments or live-chain behavior. Generated proof outputs remain private.

## Current release binding — November 9, 2026

Release candidate `90ce7b5106c714290643440f21d68527e5438125` uses Solidity
0.8.38+commit.1835d247, Cancun, optimizer 200, via IR disabled and metadata hash none.
All 32 Halmos properties passed in a fresh verification run: 5 timelock, 4 synchronization
and 23 lifecycle properties. The guarded runner exited successfully with no incomplete-proof
warnings. CI now uses that same runner, including expected property counts and rejection of
warnings, errors and failed properties. Six controlled runner checks confirmed acceptance of
complete output and rejection of warnings, errors, failed properties, missing properties and
nonzero tool exits.

The archived Solidity 0.8.38 campaign at
`e17b56d08d2255b685705e05ef310e67cd3de997` was revalidated for reuse. Checks covered 538
recorded inputs, 45 compiled job records and their native result trees, and the complete
composition validators. They account for 70 definitions, 2 constructor bases, 18
method-preservation slots, 36 synchronization witnesses and 9 claim partitions. Production
sources, proof harnesses/specifications and 483 dependency Solidity files match the archive.

The archived Certora executions targeted Osaka. Fresh Cancun/Osaka comparisons produced
identical bytecode, ABI and storage layouts for 106 Foundry artifacts and 22 Certora harness
build artifacts. The production runtime template also matches the archived campaign:
12,432 bytes, SHA-256
`e967b9b923d54e88bc26eda24d5ababe9e884cbd581bd4c1caffac04535b3851`.
This is reuse of validated archived Certora evidence, not a new Cancun Certora execution.
Archived instrumented outputs retain their original compiler configuration and hashes.
The three-Operator/two-exact-token model and other bounds below remain unchanged.
This does not bind deployment constructor arguments or establish live-chain behavior.
Raw results, validators, detailed bindings and native proof artifacts remain private.

## Scaling and sequence checks — November 9, 2026

The scaling regression suite adds a complete 5,555-Operator bootstrap with every Operator at
12,500 weight, cold per-batch gas assertions plus separate first/middle/final batch fixtures, first/middle/last removal from a funded
64-asset registry, and repeated funded synchronization with queued forfeiture across
ownership, multiplier and vault changes, starting with nonzero queued fractional dust. The invariant handler now includes independent
same-owner multiplier decreases. All five accounting invariants passed 256 runs and
25,600 calls with zero reverts in the focused security-profile run.

Measured cold call gas was 3,212,566 for the largest bootstrap batch and
102,714 / 179,098 / 248,295 for first / middle / last funded asset removal.
Separate first/middle/final bootstrap fixtures measured 3,212,566 / 3,195,466 /
1,776,261 gas. Removal assets are made claim-only during setup, before the measured
transaction. Regression limits are 5,000,000 per bootstrap batch and 300,000 per removal. These are
mock-fixture execution measurements under Foundry 1.9.0, not live-chain transaction-limit
qualification; CI uses the pinned Foundry 1.7.1 toolchain.

A separate solver run established 28 integer/array lemmas with satisfiable premises
and unsatisfiable negated conclusions. They cover aggregate conservation transformations,
append identities, mapping frames, target-asset loop progress, bootstrap progress,
index arithmetic and registry append/swap-pop preservation. The aggregate argument
represents an arbitrary selected Operator separately from the sums of all other
Operators' weights, weighted checkpoints and recorded entitlements, including pending
forfeiture. This removes collection size from the accounting algebra. An arbitrary
asset is handled through unique registry membership and processed/unprocessed loop phases.

These are abstraction-level lemmas and a source-level induction argument, not a completed
end-to-end Solidity scaling proof. Full mechanized connection of reward aggregates to
storage writes and production loops remains outstanding. The subsequent weight-only milestone below addresses
the stored weight sum and supporting bootstrap obligations through a qualified composition.
A supplementary production-code frame check with fixed Operator identities and symbolic
aggregate weight reached its assertion timeout; the symbolic-identity experiment was stopped
without a result. Neither is counted as a passing proof.
The broader economic Certora qualification remains bounded to three Operators and two exact tokens.
The new tests and mathematical results do not silently enlarge that qualification.
Detailed proof inputs and results remain private.

## Production synchronization refinement milestone — November 9, 2026

Fresh local-prover Certora runs execute the production synchronization logic for an
arbitrary selected Operator ID and arbitrary distinct untouched Operator ID in 1–5,555,
with exactly one registered reward asset. The redistribution rule permits stored aggregate
weight up to 69,437,500; the queuing rule covers zero remaining weight and existing pending
forfeiture. Both require positive newly forfeited entitlement and valid normalization,
liability-cap and arithmetic-headroom assumptions. They establish correct owner/weight
installation, scaled forfeiture accounting, preservation of another Operator's reward records and weight,
and exclusion of the transferred Operator from its own redistribution. The queue rule
also establishes accumulation into existing pending rewards. A separate successful-call
witness over conditional prestates requires a nonzero prior pending balance and an actual fractional carry.

All three rules, their generated assertions and non-vacuity checks passed. Arithmetic
calls use explicit summaries with asserted domain checks, composed with the previously
qualified four index-arithmetic and three settlement-arithmetic definitions. Their source
bindings and full-production arithmetic domains were checked; those helper solver runs
were reused rather than rerun. Fresh transition runs use Solidity 0.8.38, Cancun, optimizer
200, via IR disabled, and the pinned source-built Certora prover. Production source at
`08c87eff14f0b0c8bd65395548b21088ddcbe07f` is identical to the verified remote source at
`90ce7b5106c714290643440f21d68527e5438125`; the production runtime template hash above is
unchanged. Detailed per-rule results and instrumented-bytecode bindings remain private.

This completed a conditional transition milestone, not full scaling verification.
On its own, it does not establish that stored aggregate weight equals the sum of all Operator weights, prove
the global liability equation inductively, or qualify arbitrary asset loops, bootstrap,
all synchronization branches or repeated-call composition. The broader completed Certora
system qualification remains the earlier three-Operator/two-token model. The earlier
Halmos timeouts remain incomplete results; these fresh Certora rules are separate evidence.

## Aggregate-weight projection milestone — November 9, 2026

A composition of native abstract proofs and a reviewed source-level simulation
establishes the weight-only invariant that stored aggregate weight equals the sum of
all stored Operator weights, using an ordinary rollback-aware ghost updated on every weight storage write. Operator identities are symbolic; the
bootstrap cursor ranges over IDs 1–5,555 and its completed sentinel. Bootstrap checks
cover up to 100 additions per call,
and mutator checks cover registry lengths through 64 with nonoptimistic loop unwinding.
Constructor bases and preservation cover every mutating entry point. Supporting
invariants establish the cursor range, untouched suffix and registry-length bound.
All four abstract invariants passed their constructor bases, nine non-bootstrap
method-preservation slots each, and all native sanity checks. Composition validation
passed all 13 required rule groups, including the separate bootstrap obligations.

This conclusion combines native abstract proofs with a manually reviewed, source-bound
relational simulation. Four native production-helper frame proofs establish which
fields settlement, queuing, forfeiture recording and index updates can change.
Settlement and queue outputs are unconstrained. The weight projection omits index and
forfeiture-counter updates; those fields and reward checkpoints are excluded from the
simulation's equality relation. Actual weight writes, aggregate updates, caller control
flow and asset loops remain executed. Canonical returns and pure arithmetic results are
overgeneralized. Applying the abstract theorem to production depends on the reviewed
simulation and the linked exact-token model, not a fully mechanized full-state refinement.

The bootstrap aggregate check completed all 102 safety assertions but timed out on its
automatic non-vacuity check. A separate native successful-call witness supplies that
obligation under stronger preconditions and identical summaries/hooks. Original native
statuses are preserved. The direct mutator attempt retaining record/index storage updates
timed out after 30 minutes; it is not counted as a pass. Detailed native results, composition
validation, assumptions and bindings remain private.

The executions use Solidity 0.8.38+commit.1835d247, Cancun, optimizer 200, via IR disabled,
and the pinned source-built Certora prover. Production source at
`46b9c1833e92c6471018452f14f4ef1ca8d15fa7` matches the verified source at
`90ce7b5106c714290643440f21d68527e5438125`; the runtime-template hash above is unchanged.

On its own, this weight-accounting milestone did not prove the 69,437,500 normalized-weight
cap, global reward conservation, reward-field equivalence, arbitrary token callbacks or
live deployment behavior. The external token scene still contains two linked exact-token
implementations; the 64-slot loop domain does not qualify 64 distinct token integrations.
The broader economic qualification remains bounded to three Operators and two exact tokens. Full scaling verification remains open.

## Normalized weight cap and settlement slice — November 9, 2026

The normalized maximum-weight bound is now established by composition. Native checks
execute the production canonical guard, proving that successful reads return multipliers
in 10,000–12,500 and that values outside this range revert. A separate invariant establishes
that each arbitrary stored Operator weight is zero or in that range: its constructor base
and all nine non-bootstrap mutators pass, with asset loops bounded pessimistically at 64.
Bootstrap preservation is supplied by native assertions on all 100 possible weight writes,
loop-unwinding checks and a successful positive-weight write witness. Unwritten locations
retain their prestate normalization; reverted calls restore storage.

Combined with the previously qualified stored-sum identity and zero-weight suffix, native
finite-sum induction yields `totalEffectiveWeight <= 5,555 * 12,500 = 69,437,500`.
This remains a composition with the reviewed weight-projection simulation and the
source-level last-write/finite-sum arguments. It is not a direct native invariant over
fully unabstracted production state. The separate parameterized bootstrap attempt remained
incomplete and is not counted as a pass. The two linked exact-token assumptions remain.

Two additional native rules execute actual production settlement and arithmetic without
summaries. For an arbitrary Operator/asset pair, they prove conservation of scaled
entitlement, normalized fractional carry, the exact checkpoint update, isolation of other
pairs, unchanged selected liability/claimed/pending/index fields, and repeated settlement
idempotence. Successful execution is asserted rather than assumed. A separate fractional-carry
witness passes. All 21 native result nodes, including both non-vacuity checks, are verified.

The settlement theorem assumes weight at most 12,500, checkpoint no greater than the index,
prior fractional remainder below RAY, newly realizable scaled entitlement at most
`uint96.max * RAY`, and prior accrued rewards at most `uint96.max`. It does not prove global
reachability or preservation of these reward-domain assumptions, nor a uint96 post-accrual cap.

Both milestones bind unchanged production source at
`1fc9ba572871367a0383fbf0d58328fdaf018fea` to verified source at
`90ce7b5106c714290643440f21d68527e5438125`, with Solidity 0.8.38, Cancun, optimizer 200,
via IR disabled and the same pinned source-built Certora prover. The production runtime
template hash above is unchanged. Detailed specifications, native results and validators
remain private.

This completes the targeted weight-bound and settlement-slice checkpoint. Full reward
conservation across asset loops, forfeiture/redistribution and repeated lifecycle transitions
remains open. The next milestone below connects production settlement to one complete
asset-loop iteration and its accounting invariant.

## Production asset-iteration conservation — November 9, 2026

Fresh Certora rules execute the unchanged production forfeiture/redistribution helper
with exactly one registry asset. The complete iteration includes settlement, entitlement
clearing, forfeiture recording, redistribution or queuing, and checkpointing. Production
settlement and index arithmetic execute without summaries. Two general rules cover positive
remaining weight and zero remaining weight; five successful-call witnesses cover redistribution,
queue carry, zero forfeiture, unsettled rewards with fractional carries, and a zero-weight
Operator. All seven rules and all 70 native result nodes are verified, including seven
non-vacuity checks and generated loop-unwinding obligations. Successful execution is asserted,
not filtered by an assumption that the call did not revert.

Let `F` be the selected Operator's complete ordinary entitlement in RAY-scaled units,
including unsettled index gains; `D` the remaining weight; `I` the index; `P` the selected
queued entitlement in scaled units; and `r` the index remainder. The native rules establish:

`F + r = D * (I_after - I_before) + (P_after - P_before) + r_after`.

They also establish cleared ordinary entitlement, the new checkpoint, exact forfeiture-counter
increments, normalized fractions, and unchanged liability/funding counters. Arbitrary other
Operator/asset records, all Operator weights, and other assets' index and accounting fields
are preserved. When `F` is zero the helper skips redistribution; the old remainder may still
exceed the reduced denominator. That case is covered explicitly.

The conditional domain permits zero weight or 10,000–12,500, total weight at most 69,437,500,
and remaining weight either zero or at least 10,000. It requires checkpoint no greater than
index, normalized fractions, `F <= uint96.max * RAY`, index remainder below 69,437,500,
and explicit headroom for the index, queued amount and cumulative forfeiture counter.
These are preconditions, not newly established global reachable-state invariants.

A reviewed algebraic composition connects this transition to the per-asset liability
equation: if remaining weight equals the sum of other Operators' weights, their recorded
balances/checkpoints are framed, and the liability equation holds before the iteration,
then the index gain, queue change and remainder preserve it afterward. This aggregate
interpretation remains conditional on storage-sum correspondence. The helper removes weight
from the total before the loop; its caller installs the new Operator weight afterward.
The full processed/unprocessed loop invariant and caller continuation are not proved here.

The runs bind production source at `ad39ae5add31f2f6ec25294620829c3de84ec9fe` to verified
source at `90ce7b5106c714290643440f21d68527e5438125`, using Solidity 0.8.38, Cancun,
optimizer 200, via IR disabled and the same pinned source-built Certora prover. The production
runtime-template hash above is unchanged. Native results, exact instrumented-bytecode bindings,
specifications and validators remain private.

This completes the one-iteration milestone. Full global reward conservation still requires
storage-linked aggregate invariants, registry/loop composition, and preservation of the
arithmetic domains across lifecycle transitions. The broader economic qualification remains
bounded to three Operators and two exact tokens; this result does not silently enlarge it.

## Historical Solidity 0.8.33 campaign

The following campaign details and toolchain table describe the earlier Solidity 0.8.33
execution; the current release evidence is distinguished above.

The October 24–25, 2026 campaign completes the stated bounded verification through a
composition of native proofs and successful-call witnesses. Production Solidity was unchanged.
The versioned source and verification inputs match commit
`78144c2d9b86d9b9e5a06c8ae74af44a591a6f10` byte for byte. Detailed proof inputs, native
reports, models, commands, compiler bindings and execution records remain private.

## Coverage

| Coverage | Result |
| --- | --- |
| Halmos: timelock roles and delay | 5 checks pass |
| Halmos: synchronization and installed weight | 4 checks pass |
| Halmos: lifecycle, authority, retirement and bounded bootstrap | 23 checks pass |
| Certora: index and settlement arithmetic | 7 definitions pass |
| Certora: accounting and exact-token solvency | 8 definitions pass |
| Certora: structural conservation | 3 definitions pass |
| Certora: activation, transfers, forfeiture and claims | 10 definitions pass |
| Coupled normalization and economic conservation | Both constructor bases and all 18 method-preservation obligations complete by composition |
| Synchronization partition | Exact classifier; preservation for six transition types, three Operator positions and both assets; 36 native execution witnesses |
| Claim preservation | No-op, activation and transfer for all three Operator positions; 9 preservation partitions completed by composition and 9 successful execution witnesses |

The 70 original Certora definitions map to 29 native verified definitions, 39 synchronization
definitions discharged by stronger all-path proofs, and the two completed coupled invariants.
This is a composition result rather than 70 native whole-job passes.

The 32 Halmos checks and the 28 Certora prerequisite definitions were retained after checking
input identity and their completed native evidence. The closure uses the source-built prover;
no hosted jobs were submitted for this execution.

## How the proofs compose

Normalization and economic conservation are proved together. Each has a verified constructor
base and preservation for registration, deposit enablement, reward ingress, synchronization,
claims, pending-forfeiture flushing, reward preview, surplus recovery and deregistration.
Their predicates are used as prestate hypotheses. Structural invariants and production
arithmetic are established independently.

Three all-path synchronization theorems cover the original 36 transition-preservation cases
and the three by-Operator definitions. The classifier proves the six cases disjoint and
exhaustive: no-op, activation, multiplier decrease, vault entry, vault exit and ownership
change. Owners, multipliers, amounts, remainders, registry membership and registry order
remain symbolic within the scene bounds.

Claims are partitioned by the three production synchronization branches and Operator position.
The tracked asset and claimed asset remain symbolic. Checks cover payout, liability changes,
settlement, other-Operator state, normalization and the complete economic equation. Separate
proofs establish that assets outside the linked scene retain normalized accounting.

The economic equation is:

```text
liability * RAY + sum(weight * checkpoint)
  == indexRemainder + totalWeight * index + sum(recordedEntitlement)
```

With the independently proved aggregate-weight invariant, this is equivalent to liability scaled by RAY
equaling all complete scaled entitlements plus the index remainder. Entitlements include
accrued amounts, unsettled index entitlement, settlement remainders and queued forfeitures.
Retired assets retain historical records while live liability expires.

Only the two pure arithmetic helpers are replaced by quotient/remainder relations in the
universal accounting proofs. Every caller-domain condition remains an assertion. Four
unconditional algebraic lemmas establish product identities before their instantiation in
router proofs. Asset-isolation proofs instead overapproximate the pure helpers by arbitrary
returns without storage writes, proving isolation independently of arithmetic outputs.

Completed safety subrules and explicit native SAT witnesses are composed without changing
any original job status. Earlier monolithic and automatic-sanity attempts remain incomplete.
Two transfer runs completed every production-state assertion but timed out on a pre-call algebra identity. A
separate generic proof establishes that exact identity under weaker preconditions, using
an independently proved product lemma. Their completed checks are reused in the composition.
The 36 synchronization witness goals all produced verified models; their separate aggregate
assertion group timed out. Those goals provide existence evidence only. Universal safety is
supplied by the completed preservation proofs. No timeout, unknown, vacuous rule or unrun
obligation is labeled a native pass.

## Bounds and assumptions

The router scene contains three initialized Operators and two distinct linked exact-transfer
tokens. Operator-addressed calls are restricted to those three positions, and registration is
restricted to the linked tokens. Canonical dependencies are modeled. Loops are checked
pessimistically with bound 4; unwinding conditions are asserted.

Operational invariants begin after bootstrap. Separate Halmos properties execute bounded
production bootstrap batches and finalization, including arbitrary valid cursors and an
abstract prior aggregate. This is not symbolic execution over all 5,555 Operators. Registry
removal checks use two and three assets, rather than all 64 slots.

Production index arithmetic covers amounts through `uint96.max`, fractional input below
`1e27`, prior index remainder below 69,437,500 and denominators 10,000–69,437,500.
Settlement covers weights 0–12,500, normalized prior remainder and scaled entitlement through
`uint96.max * 1e27`. Router composition uses the narrower three-Operator total of at most
37,500. Valid-call properties state arithmetic headroom; unlimited lifetime capacity is not
proved.

Token behavior follows the linked exact-transfer models. Allowance policies, callbacks,
rebasing and arbitrary selector-specific token behavior are outside that model. The results
establish the stated bounded properties; fork checks and live deployment validation are
separate evidence.

## Reproduction and complementary evidence

The versioned proof suites and runners remain available. The hosted runner requires a
credential and submits remote jobs; this closure instead used the source-built prover with
private, decomposed proof inputs. Running only the unchanged monolithic economic suite may
still time out. The completion record binds each retained or composed obligation to its
actual compiled inputs and native result.

At the time of this historical campaign, CI ran only the timelock and synchronization
Halmos suites. Current CI runs all three suites through the guarded runner. Earlier mutation checks and 78 passing
non-fork Foundry tests remain complementary historical evidence; this closure did not rerun
those tests or add fork, live-chain or deployment evidence.

## Toolchain and bindings

| Component | Verified configuration |
| --- | --- |
| Solidity | 0.8.33+commit.64118f21; Cancun; optimizer 200; via IR disabled |
| Foundry | 1.7.1 |
| Halmos | 0.3.3 |
| Certora prover source | `f5f77783430449791186f7812ebd53addf22cabd` |
| Runtime and solvers | Java 21.0.12.1; Z3 4.16.0; CVC5 1.4.2 |
| forge-std | `bf647bd6046f2f7da30d0c2bf435e5c76a780c1b` |
| OpenZeppelin | `5fd1781b1454fd1ef8e722282f86f9293cacf256` |

The prover JAR SHA-256 is
`a868bbe87a01002e5955cfd2084ac8817818cd64380ae96227a604d4d22044ec`.
The production source SHA-256 is
`a196ec19bb42e5f1a089bd0331bbb97c2e3d1844cc84b1449ef3249c5367c284`.

The metadata-free production runtime template is 12,423 bytes, SHA-256
`995e87587fd65cd0e74ee0171b6cdd57e67616494c92fbd37da162a846af4912`.
It contains unresolved immutables and is not a deployed runtime hash. Each proof retains its
own compiler output and instrumented-bytecode hashes in the private evidence archive.
