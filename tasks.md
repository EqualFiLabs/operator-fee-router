# Implementation Plan: Operator Fee Router Diamond

## Overview

The router is built bottom-up, starting from storage and the Diamond core, then the initializer, reward accounting,
registration and validity, and claims and views. Gas checks, invariants, fork tests, formal verification, deployment
tooling and a release-candidate review follow.

New code goes under `src/diamond/` and `test/diamond/`. The V1 sources and tests stay as they are. The existing CI
already runs `forge build --sizes`, the security-profile tests and Halmos, so new suites join those jobs automatically.

Groups 1–16 built the router against a transfer record kept by the Statics Diamond. Group 17 replaces that with the
router taking the Genesis consumer and distributor roles itself, so the references to `IStaticsTransferSource` and the
Statics view in earlier groups describe the code as it was then.

Each top-level group is one or two commits.

## Tasks

- [x] 1. Build configuration and interfaces
  - [x] 1.1 Embed metadata in every build
    - Details:
      - Modify `foundry.toml`: set `bytecode_hash = "ipfs"` and add `cbor_metadata = true`.
      - New `scripts/check-metadata.sh`: fails if any release artifact's deployed bytecode lacks the CBOR trailer with
        an `ipfs` entry.
    - _Requirements: 19.1, 19.2_
  - [x] 1.2 Interfaces (new, under `src/diamond/interfaces/`)
    - Details:
      - `IDiamondCut` and `IDiamondLoupe`.
      - `IStaticsTransferSource`: the four Statics views.
      - `IActivationRegistryReader`: `genesisCollection`, `multiplierBps`, `activeConsumer`.
      - `IOperatorFeeRouterDiamond`: the combined surface, with enums, events and errors.
      - Reuse `src/interfaces/IOperatorCollection.sol` unchanged.
    - _Requirements: 1.1, 15.1, 15.3, 16.1, 18.1_
  - [x] 1.3 Shared types (new `src/diamond/shared/RouterTypes.sol`)
    - Details: `FacetCut`, `Facet`, `Registration`, `RewardBook`, `OperatorAssetState`, `RegistrationStatus`,
      `SyncResult`, plus constants.
    - _Requirements: 4.3, 5.5, 9.2, 13.2_

- [x] 2. Diamond core and governance
  - [x] 2.1 `LibRouterStorage` and the `LibDiamond` storage layout
    - Details:
      - Two ERC-7201 namespaces, with slots computed as constants.
      - New `test/diamond/StorageLayout.t.sol` pins the slots and field offsets.
    - _Requirements: 1.2_
  - [x] 2.2 `LibDiamond` cut logic
    - Details: add, replace and remove selectors; the init `delegatecall`; the `cutsDisabled` latch; authority and
      pending authority; the ERC-165 map.
    - _Requirements: 1.1, 1.3, 1.4, 2.2_
  - [x] 2.3 `OperatorFeeRouterDiamond`
    - Details:
      - The constructor applies the cuts and runs the init.
      - `fallback` dispatches to facets and rejects ETH.
      - `receive` reverts.
    - _Requirements: 1.1, 12.3_
  - [x] 2.4 `DiamondCutFacet` and `DiamondLoupeFacet`
    - _Requirements: 1.1, 1.3, 1.4, 2.2_
  - [x] 2.5 `LibGuard`
    - Details: the shared reentrancy status, `enforceAuthority`, and `enforceAssetManager`, which calls the
      proposer-role check inside try/catch and fails closed.
    - _Requirements: 4.1, 4.4, 17.1_
  - [x] 2.6 `GovernanceFacet`
    - Details:
      - Two-step authority handover.
      - `renounceAuthority`, allowed only once the router is finalized.
      - `finalize` and `finalized`.
      - `setMaturityDelay`, bounded to 1 hour–14 days.
    - _Requirements: 1.5, 2.1–2.7, 13.2, 13.3_
  - [x] 2.7 `test/diamond/DiamondLifecycle.t.sol`
    - Details:
      - Constructor cut, loupe and ERC-165.
      - Cuts restricted to the authority.
      - After finalize, every cut reverts; `finalize()` changes nothing else.
      - Handover and renounce gating.
    - _Requirements: 1.1–1.5, 2.1–2.7 (Properties 8, 9)_

- [x] 3. Initializer and test fixture
  - [x] 3.1 `src/diamond/init/OperatorFeeRouterInit.sol`
    - Details: every Req 3 check, including that the Statics recovery vault equals the collection vault. Sets the
      6-hour maturity, the reentrancy status and the ERC-165 IDs.
    - _Requirements: 3.1–3.8, 13.1, 15.2_
  - [x] 3.2 Selector registry (new `src/diamond/libraries/RouterSelectors.sol`)
    - Details: the single source of each facet's selectors, used by the fixture, the deploy script and the loupe tests.
    - _Requirements: 1.1, 19.3_
  - [x] 3.3 Fixture and mocks
    - Details:
      - New `test/diamond/Fixture.sol`.
      - New `test/diamond/mocks/MockStaticsSystem.sol`:
        - a collection with the transfer hook;
        - a registry with tiers, `activeConsumer` and a reset on transfer;
        - a transfer source that mirrors Statics nonce and `lastTransferAt` tracking, with switchable revert and
          malformed-return modes.
      - Reuse `test/mocks/MockTokens.sol`. Add reentrant, rebasing, false-returning and 19-decimal tokens under
        `test/diamond/mocks/`.
    - _Requirements: 14, 17.3, 18.2_
  - [x] 3.4 `test/diamond/Initialization.t.sol`
    - Details: each initialization revert, plus a re-init attempt through a later cut.
    - _Requirements: 3.1–3.8 (Property 10)_

- [x] 4. Checkpoint: `forge fmt --check`, `forge build --sizes` (every facet under 24 KB) and the diamond tests pass.
  Ask if questions come up.

- [x] 5. Reward accounting
  - [x] 5.1 `LibExactTransfer`
    - Details: `pullExact` and `pushExact` with V1's balance-delta checks.
    - _Requirements: 5.4, 10.6, 17.3_
  - [x] 5.2 `LibRewards`
    - Details:
      - `settle`, `settleAll`, and `settlementDelta` (a copy of V1's).
      - `distribute`: merges the held forfeiture, normalizes the remainder, then either holds the amount or raises the
        index through `LibIndexMath`.
      - Forfeiture totals.
    - _Requirements: 5.6, 8.2, 8.3, 11.3_
  - [x] 5.3 `RewardAssetFacet`
    - Details: register, enable and deregister assets; recover surplus; asset views. Cap of 64, swap-and-pop removal.
    - _Requirements: 4.1–4.6, 12.1, 12.2_
  - [x] 5.4 `RewardDepositFacet`
    - Details: `addRewards`, `redistributeHeldForfeiture`, `bootstrapFinalized`, `totalEffectiveWeight`.
    - _Requirements: 5.1–5.7, 8.6, 15.1, 15.2_
  - [x] 5.5 Tests
    - Details:
      - `RewardAssets.t.sol`.
      - `Deposits.t.sol`.
      - A differential fuzz checking that `LibRewards.settlementDelta` matches V1 through the existing V1 harness.
    - _Requirements: 4, 5, 11, 12 (Properties 1, 2, 11, 12, 14)_

- [x] 6. Registration and validity
  - [x] 6.1 `LibRegistration` reads
    - Details:
      - `readTransferState`: a low-level `staticcall` that accepts exactly 64 bytes of return data.
      - `trackingAvailable`.
      - A bounded multiplier read.
      - `status`.
    - _Requirements: 7.1, 9.2, 14.1, 14.2, 18.1_
  - [x] 6.2 `LibRegistration` transitions
    - Details: `register`, `upgrade`, `forfeit`.
    - _Requirements: 6.5–6.7, 8.1–8.5, 9.1, 9.3_
  - [x] 6.3 `OperatorFacet`, registration and sync
    - Details: `registerOperator(s)` and `syncOperator(s)`, with `MAX_OPERATOR_BATCH`.
    - _Requirements: 6.1–6.8, 7.2–7.4_
  - [x] 6.4 Tests
    - Details:
      - `Registration.t.sol`: owner only (approvals rejected), vault, maturity edges, delay change, batch limit.
      - `Validity.t.sol`: sale, round trip, round trip with the view down, `recoverToVault`, tier upgrade, multiplier
        drop, keeper batch.
      - `DegradedTracking.t.sol`.
    - _Requirements: 6, 7, 8, 9, 13.3, 14 (Properties 4, 6, 7, 13, 15, 16)_

- [x] 7. Claims and views
  - [x] 7.1 Claims
    - Details: `claimOperatorRewards` and `claimOperatorRewardsBatch` (one exact transfer per asset).
    - _Requirements: 10.1–10.6_
  - [x] 7.2 `RouterViewFacet`
    - Details: registration views, `eligibleAt`, pending rewards (zero unless the registration is valid), tracking
      availability, dependency getters and constants.
    - _Requirements: 7.5, 14.3, 15.3, 16.2, 16.3_
  - [x] 7.3 Tests
    - Details:
      - `Claims.t.sol`.
      - `Compatibility.t.sol`: calls the Diamond through Bonanza's and Rooms' router interface, including the
        zero-weight readiness gate.
      - `Safety.t.sol`: cross-facet reentrancy through a token hook, plus inexact transfers in and out.
      - A loupe test: every selector installed, no collisions.
    - _Requirements: 1.1, 10, 15, 16.1, 17 (Property 5)_

- [x] 8. Checkpoint: the full local diamond suite, formatting and sizes pass. Commit the slices. Ask if questions come
  up.

- [x] 9. Gas, invariants and fork
  - [x] 9.1 `test/diamond/Gas.t.sol`
    - Details: register, sync-forfeit, upgrade and claim at 1, 4 and 64 assets. Set the final `MAX_OPERATOR_BATCH` and
      record the measurements in the docs.
    - _Requirements: 6.8, 7.4, 10.5_
  - [x] 9.2 `test/diamond/invariant/RouterInvariant.t.sol` and its handler
    - Details: the handler covers register, transfer, round trip, activation, deposit, sync, claim, deregister and
      recover, with bounded inputs so that `fail_on_revert` holds.
    - _Requirements: 4, 5, 8, 11 (Properties 1–4, 7, 11–13, 16)_
  - [x] 9.3 `test/diamond/fork/RouterDiamondFork.t.sol`
    - Details:
      - Env-gated, on a pinned chain 4663 block.
      - Uses the real collection, registry and vault (buy, redeem, `recoverToVault`).
      - A test transfer-tracking consumer is installed by impersonating the registry owner.
      - A full end-to-end run with Statics' reworked tracking belongs in the Statics repository once its transfer
        tracking is updated.
    - _Requirements: 7, 8, 18.2, 19.5_

- [x] 10. Formal verification
  - [x] 10.1 Certora
    - Details: new `certora/harness/RouterDiamondCertoraHarness.sol`, plus specs and configs ported from V1's
      accounting, conservation and settlement-math specs.
    - _Requirements: 11 (Properties 1–3, 7, 12)_
  - [x] 10.2 Halmos
    - Details: new `test/formal/RouterDiamond*.halmos.t.sol` covering the finalize latch, the validity check and
      registration gating, added to `scripts/run-halmos.sh`.
    - _Requirements: 2, 6, 7, 14 (Properties 6, 8, 9, 15)_
  - [x] 10.3 Results summary
    - Details: a summary section in `docs/formal-verification-results.md`. Raw artifacts are not committed.

- [x] 11. Checkpoint: CI is green on the branch and the formal results are recorded. Ask if questions come up.

- [x] 12. Deployment tooling and docs
  - [x] 12.1 `script/DeployOperatorFeeRouterDiamond.s.sol`
    - Details:
      - Deploys the facets, the init and the Diamond with its cuts.
      - Asserts the chain ID, that authority is the router timelock, and the timelock's delay.
      - Writes the manifest.
    - _Requirements: 19.3, 19.5_
  - [x] 12.2 Deployment manifest
    - Details: a schema for `deployments/4663/operator-fee-router-diamond.json` (facet addresses, runtime code hashes,
      selectors, compiler, Standard JSON reference), plus validator cases in `test/test_deployment_manifest.py`.
    - _Requirements: 19.3_
  - [x] 12.3 `test/diamond/Deployment.t.sol` and CI
    - Details: dry-runs the script and checks selectors against `RouterSelectors`. Adds the metadata check step to CI.
    - _Requirements: 19.1, 19.2_
  - [x] 12.4 `docs/diamond-deployment.md` runbook
    - Details, in order:
      1. Fork rehearsal.
      2. Metadata check.
      3. Broadcast.
      4. Standard JSON retention.
      5. Full-match verification of every contract before any asset is registered.
      6. Register at least one Operator before repointing Bonanza or Rooms.
      7. Finalize, once the criteria are met, including a settled Statics consumer.
    - _Requirements: 19.4, 19.5_
  - [x] 12.5 Architecture docs
    - Details: `docs/diamond-architecture.md`, plus a `README.md` update explaining V1 and the Diamond router.
    - _Requirements: 16, 18_

- [x] 13. Release candidate review
  - [x] 13.1 Independent review of the committed candidate.
  - [x] 13.2 Fix confirmed findings in separate commits, then rerun the affected suites and the release gates.
  - [x] 13.3 Record the resulting rules in the specification.
    - Details: batch registration forfeits every stale entry first (6.9); cuts never route to the Diamond or remove
      the loupe (1.6, 1.7); reward-asset onboarding exclusions (4.7); the final manifest binds the creation
      transaction and release build (19.6).
    - _Requirements: 1.6, 1.7, 4.7, 6.9, 19.6_

- [x] 14. Final checkpoint: all tests, invariants, sizes, formatting and the metadata check pass, and formal results
  are summarized.

- [x] 15. Finalization safeguards
  - [x] 15.1 Reject removal of `diamondCut` and `finalize`, alongside the loupe, with `SelectorRequired`.
    - Details: modified `LibDiamond.sol`, `IRouterErrors.sol`; tests in `DiamondLifecycle.t.sol`.
    - _Requirements: 1.7_
  - [x] 15.2 Check the latch in `LibDiamond.diamondCut` so a facet calling the library cannot cut after finalization.
    - Details: modified `LibDiamond.sol`, `DiamondCutFacet.sol`; a library-calling test facet in `DiamondLifecycle.t.sol`.
    - _Requirements: 2.8_
  - [x] 15.3 Add the read-only `--before-finalize` check to the finalizer and the runbook's finalize step.
    - Details: modified `script/finalize-diamond-deployment.py`, `test/test_diamond_manifest.py`,
      `docs/diamond-deployment.md`.
    - _Requirements: 2.9, 19.7_
  - [x] 15.4 Extend the Halmos removal property to `diamondCut` and `finalize`, and prove that a library-calling facet
    cannot cut after finalization.
    - _Requirements: 1.7, 2.8_

- [x] 16. Checkpoint: all tests, formal runs and CI pass on the safeguards, and formal results are summarized.

- [x] 17. Genesis roles
  - [x] 17.1 Router-recorded transfers
    - Details:
      - New `GenesisFacet` consumer callback (`onGenesisTransition`) and permissionless `acceptGenesisConsumerRole`.
      - New `TransferState` record; `LibRegistration` reads it and checks that the router is the active consumer.
      - Removed `IStaticsTransferSource` and the gas-capped Statics view reads.
    - _Requirements: 6.3, 7.1, 14, 18_
  - [x] 17.2 Derived initialization
    - Details: `InitParams(operatorCollection, feeReceiver, treasury, genesisRewardShareBps)`; the registry, vault,
      STATICS and numeraire are read from the collection and Fee Receiver. `feeReceiver` takes the old
      `staticsDiamond` slot and the Genesis fields are appended.
    - _Requirements: 3_
  - [x] 17.3 Fee distribution
    - Details: new `LibGenesisFees`; `harvestGenesisFees`, `acceptGenesisDistributorRole`, the share and treasury
      setters; collection before registration and weight upgrades, at most once per call.
    - _Requirements: 6.10, 9.4, 20_
  - [x] 17.4 Recovery distribution
    - Details: the vault and Fee Receiver recovery interface; new `LibRewards.credit`.
    - _Requirements: 8.7, 21_
  - [x] 17.5 Tests
    - Details: new `GenesisRoles.t.sol`; reworked `DegradedTracking.t.sol`, `Initialization.t.sol` and the mocks; the
      invariant handler drives fee collection and recovery and checks the fee split.
    - _Requirements: 3, 6.10, 9.4, 14, 18, 20, 21 (Properties 15, 19–22)_
  - [x] 17.6 Fork
    - Details: new `fork/RouterGenesisHandoffFork.t.sol` at a pinned chain 4663 block: deploys through the real script,
      runs the Genesis Handoff against the deployed contracts, then sales, round trips, activations, fees from real
      swaps, a credit default and recovery, and caller checks. Replaces `fork/RouterDiamondFork.t.sol`.
    - _Requirements: 19.5, 22_
  - [x] 17.7 Deployment tooling
    - Details: the deploy script installs eight facets and records the Fee Receiver, Treasury and share; the
      finalizer rebuilds the new initializer call, checks the settings when writing the final manifest, and requires
      both Genesis roles before finalization.
    - _Requirements: 19.3, 19.6, 19.7_
  - [x] 17.8 Formal verification
    - Details: the Certora harness includes `GenesisFacet`, so the parametric rules cover the new entry points; a new
      rule proves the exact fee split; the configuration rule covers the share and treasury. The Halmos registration
      gate uses the consumer check.
    - _Requirements: 11, 20 (Properties 1, 2, 20, 22)_
  - [x] 17.9 Docs: README, architecture, deployment runbook (Genesis Handoff), formal results summary.
    - _Requirements: 19, 22_
  - [x] 17.10 Share changes, handoffs and claim-only assets
    - Details: a share change collects first; a handoff away releases held STATICS to registered Operators instead of
      migrating it; pending recovery is accepted only inside a handoff to the router; the initializer rejects the
      Diamond as Treasury; a claim-only asset takes no Genesis value. Unit and fork tests for each, and the Genesis
      storage fields pinned.
    - _Requirements: 3.3, 20.5, 20.7, 21.4–21.7_

- [x] 18. Upgrade rehearsal
  - [x] 18.1 A fork check that applies a proposed cut and then runs an Operator transfer, a registration and a claim,
    run before every cut executes. Built with the adversarial fork suite as task 20.6.
    - _Requirements: 19.8_

- [x] 19. Checkpoint: all tests, formal runs and CI pass on the Genesis roles, and formal results are summarized.

- [x] 20. Adversarial fork rehearsal (`scripts/diamond-rehearsal/`, new)
  - [x] 20.1 Runtime
    - Details: upstream preflight; tracked-source export into the run directory with the commit, dirty state and tree
      hash recorded; build and metadata check there; detached Anvil supervisor with redacted output; per-write
      endpoint, client, chain, anchor and ownership-marker guards; actors derived per run and checked for inherited
      code; mined expected failures with exact selectors and unchanged books; recorded calls for failures only a
      deployed Genesis contract could cause; Anvil snapshots for isolated scenarios; owner-only evidence.
    - _Requirements: 23.1, 23.3, 23.4, 23.9_
  - [x] 20.2 Real deployment
    - Details: deploy through `DeployOperatorFeeRouterDiamond.s.sol` against the fork, adopt its transactions as
      evidence, write the final record with the finalizer, compare every runtime code with the build, and show that
      the finalizer rejects a tampered candidate and that the pre-finalize check fails before the handoff and passes
      after it.
    - _Requirements: 19.6, 19.7, 23.2_
  - [x] 20.3 Probe and fixtures (`test/rehearsal/DiamondRehearsal.sol`, new)
    - Details: a probe that sums Weights, registrations, stale registrations and pending rewards across all Operators
      and finds free Operators; a stand-in consumer, a successor distributor, an extra facet and a facet whose
      transfer callback reverts.
    - _Requirements: 23.5, 23.6_
  - [x] 20.4 Scenarios
    - Details: before the handoff; the Genesis Handoff; registration and maturity abuse; transfers, late purchases,
      round trips, vault returns and activation upgrades; pool fees from real swaps, late registration, share and
      Treasury changes through the timelock; a real credit default; hostile tokens, donations, surplus recovery,
      claim-only assets and expiry; 64 assets and their gas; the consumer moving away and back; the distributor
      moving away with and without registered Operators; cuts and the upgrade check; authority handover,
      Finalization and renouncing. The invariant audit after every successful state change.
    - _Requirements: 23.4, 23.5, 23.6_
  - [x] 20.5 Seeded sequence, coverage and offline check
    - Details: at least 160 seeded steps over deposits, claims, sales, round trips, syncs, registrations, swaps and
      fee collections, time, donations and unauthorized calls, audited after each; selector coverage from the loupe;
      `verify.py` rejecting incomplete, diagnostic, mismatched or wrongly credited evidence.
    - _Requirements: 23.7, 23.8, 23.9_
  - [x] 20.6 Upgrade check
    - Details: `rehearse.py upgrade CUT_JSON [--manifest FINAL_RECORD]` executes the cut through the timelock and runs
      the post-cut check; the upgrade scenario shows it passing for a reviewed facet copy and failing for a cut that
      breaks the transfer callback. Closes task 18.1.
    - _Requirements: 19.8, 23.10_
  - [x] 20.7 Unit tests and CI
    - Details: guard, redaction, cut-reader and offline-checker tests run with the existing Python tests in CI.
    - _Requirements: 23.1, 23.9, 23.10_
  - [x] 20.8 Docs
    - Details: the rehearsal README, the runbook's rehearsal and upgrade steps, and a committed results summary.
    - _Requirements: 19.8, 23.9_

- [ ] 21. Checkpoint: a complete rehearsal passes from a clean commit, its offline check passes, CI is green and the
  results summary is committed.

## External Changes (tracked outside this repository)

- Statics: none. The deployed Genesis contracts are used as they are; the Statics Diamond transfer-tracking change is
  withdrawn, along with the separate registration wipe.
- Genesis Owner: the Genesis Handoff, after full-match verification and asset registration.
- Bonanza: flush tip, router approval as a BONANZA consumer, and repointing to the new router.
- Rooms: repointing to the new router.
