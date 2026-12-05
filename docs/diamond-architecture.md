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
later cut reverts and nothing else changes. The latch is checked in the shared cut library, so it also stops any other
facet that calls that library. After finalization the authority keeps asset management, surplus recovery, the
maturity-delay setting and authority handover. It can renounce authority only after finalization.

Cuts can replace the loupe, `supportsInterface`, `diamondCut` and `finalize` but never remove them. Removing
`diamondCut` would stop upgrades while `finalized()` still reported false, and removing `finalize` would make
finalization, and with it renouncing authority, impossible.

The latch freezes whatever facets are installed when `finalize()` runs. Facet code can write the Diamond's storage
directly, so a facet installed before finalization could still change routing afterwards without going through the
library. Finalization therefore only freezes audited code if the installed facets are exactly the release build. The
deployment runbook checks this before `finalize()` executes.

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

A sale, a sell-and-buy-back and a return to the vault all advance the nonce. The nonce can be missing in two ways:
the Statics view stops answering, or Statics stops being the registry's active consumer and its nonces freeze. Either
needs a Statics upgrade, consumer migration or fault. Meanwhile only the multiplier check catches a sell-and-buy-back:
a transfer resets activation to the base multiplier of 10,000, so a round trip of a registration whose stored weight
is 10,000 goes undetected. That includes an Operator activated after registering but not synced or claimed since; any
sync or claim after an activation raises the stored weight and closes the gap.

Claims, syncs and re-registration check validity before acting. Anyone can sync an Operator or a batch of up to 32. A
batch registration processes every stale entry before it creates any registration, so the batch never shares in the
forfeitures it triggers.

A stale registration is settled at its stored weight, every unclaimed amount is forfeited, its weight is removed and
the registration is deleted. Forfeited value is indexed across the remaining registered weight; the forfeited
Operator's checkpoint moves after that index increase, so neither it nor its next registration shares in its own
forfeiture. When no weight remains, the value is held per asset and released into the index by the next deposit or by
anyone calling `redistributeHeldForfeiture`. Whoever is registered at that point receives all of it, which can be
the first registrant after the weight reached zero, including the next owner of a forfeited Operator.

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

Only exact-transfer, non-rebasing ERC-20s are supported. Before registering an asset, also confirm that:

- its issuer cannot burn or seize the router's balance without a transfer. After such a burn the asset is
  undercollateralized and deposits are still accepted; disable its deposits if it happens;
- its balances cannot be moved through a second contract address. Surplus recovery through that address would treat
  the registered asset's backing as surplus.

Issuer-controlled stablecoins need this check explicitly; for example, confirm whether USDG's issuer can wipe a frozen
holder's balance, and record the decision.

## Integration

Bonanza and Rooms keep their existing interface: `addRewards`, `isRewardAsset`, `rewardAssetEnabled`,
`bootstrapFinalized` (true once initialized) and `totalEffectiveWeight`. Their readiness checks require nonzero
weight, so register at least one matured Operator before pointing either game at the router. Deposits revert while no
weight is registered.

## Operations

No keeper is required. Every transition is permissionless, and the party that benefits triggers it:

- an owner's claim or sync raises its weight after an activation;
- the next owner's registration, or any registrant's sync, forfeits a stale registration and redistributes it;
- the next deposit releases held forfeitures.

Without a keeper, stale registrations wait until someone touches them. Their value is never lost, but it goes to whoever
is registered when they are processed. A keeper is still useful: syncing registered Operators after activations and
transfers keeps stored weights current and forfeitures prompt. Monitor `transferTrackingAvailable()`: it turns false
whenever the nonce check is degraded.

## Gas

Registration, upgrade and forfeiture cost scales with the number of registered assets; deposits and claims do not.
See the measurements in [`design.md`](../design.md#error-handling). At realistic asset counts a full batch of 32 fits
comfortably in one transaction; at the 64-asset cap, keepers size batches from the per-Operator cost.
