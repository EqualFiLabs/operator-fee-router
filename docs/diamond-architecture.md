# Operator Fee Router Diamond architecture

The Operator Fee Router Diamond replaces V1's automatic enrolment with owner registration. It keeps V1's per-asset
RAY index accounting and runs behind an EIP-2535 Diamond that governance can finalize permanently. The full
specification is in [`requirements.md`](../requirements.md), [`design.md`](../design.md) and
[`tasks.md`](../tasks.md).

## Trust boundary

The router reads three things and is never called by Statics:

- `ownerOf(id)` from the Statics Genesis collection;
- `multiplierBps(id)` and `activeConsumer()` from the activation registry;
- `genesisTransferState(id)` and `genesisTransferTrackingStartedAt()` from the Statics Diamond, which records a
  per-Operator transfer nonce and last transfer time through the registry's transfer callback.

No router code runs during a Genesis transfer, so a router fault can never block a transfer, and the reward-asset
cap can stay at 64.

## Governance and finalization

The constructor installs every facet and runs the one-time initializer in the deployment transaction. Authority goes
straight to the existing 24-hour router timelock; the deployer holds no power. Accounts with `PROPOSER_ROLE` on that
timelock can register reward assets and toggle deposits directly, as in V1. The role lookup fails closed if authority
ever moves to an account that does not implement AccessControl.

Until finalization the authority can upgrade facets through `diamondCut`. `finalize()` sets a permanent latch: every
later cut reverts and nothing else changes. After finalization the authority keeps asset management, surplus recovery,
the maturity-delay setting and authority handover. It can renounce authority only after finalization.

Dependency addresses are fixed at initialization. If Statics ever replaces the Diamond that serves as the registry's
consumer, only a cut before finalization can repoint the router; after finalization, new registrations would stay
closed. Finalize only once the Statics consumer arrangement is settled.

## Registration

Only the current owner can register an Operator, and only when:

- the owner is not the Genesis vault;
- Statics transfer tracking has started, the Statics Diamond is the registry's active consumer, and its transfer view
  answers;
- the maturity delay (6 hours by default, adjustable from 1 hour to 14 days) has passed since the later of the last
  transfer and tracking start.

A registration stores the owner, the transfer nonce and the current multiplier as its weight, and starts at the
current index of every reward asset. A changed maturity delay applies only to later registrations.

## Validity and forfeiture

A registration is valid while:

- the stored owner is still `ownerOf`;
- the stored nonce equals the live nonce, whenever the Statics view answers; and
- the live multiplier is not below the stored weight.

A sale, a sell-and-buy-back and a return to the vault all advance the nonce. A transfer also resets activation, so a
round trip of an activated Operator is caught even when the nonce cannot be read. An unactivated Operator's round trip
during a Statics outage is not detectable from current state; the nonce check resumes once the view answers.

Claims, syncs and re-registration check validity before acting. Anyone can sync an Operator or a batch of up to 32.
A batch registration processes every stale entry before it creates any registration, so the batch never shares in the
forfeitures it triggers.
A stale registration is settled at its stored weight, every unclaimed amount is forfeited, its weight is removed and
the registration is deleted. Forfeited value is indexed across the remaining registered weight; the forfeited
Operator's checkpoint moves after that index increase, so neither it nor its next registration shares in its own
forfeiture. When no weight remains, the value is held per asset and released into the index by the next deposit or by
anyone calling `redistributeHeldForfeiture`.

Stale weight stays in `totalEffectiveWeight` until processed. Deposits never touch registrations: a stale
registration's share of later deposits is recovered and redistributed when it is processed.

A higher multiplier for the same owner is applied on sync after settling every asset at the old weight.

## Accounting

Each asset keeps V1's RAY index with a full-precision remainder, a `uint96` liability cap, exact-transfer checks on
every token movement, and a 64-asset cap with claim-only expiry:

- `setRewardAssetEnabled(asset, false)` stops deposits; claims continue.
- `deregisterRewardAsset(asset)` on a claim-only asset expires every remaining entitlement, including held
  forfeitures, frees its slot and forbids re-registering that address.
- `recoverSurplus` moves only balances above the asset's liability.

`totalAdded = totalClaimed + liability + expiredRewards` holds for every asset. Native ETH is rejected.

## Integration

Bonanza and Rooms keep their existing interface: `addRewards`, `isRewardAsset`, `rewardAssetEnabled`,
`bootstrapFinalized` (true once initialized) and `totalEffectiveWeight`. Their readiness checks require nonzero
weight, so register at least one matured Operator before pointing either game at the router. Deposits revert while no
weight is registered.

## Gas

Registration, upgrade and forfeiture cost scales with the number of registered assets; deposits and claims do not.
See the measurements in [`design.md`](../design.md#error-handling). At realistic asset counts a full batch of 32 fits
comfortably in one transaction; at the 64-asset cap, keepers size batches from the per-Operator cost.
