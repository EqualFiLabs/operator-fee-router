# Operator Fee Router Diamond architecture

The Operator Fee Router Diamond replaces V1's automatic enrolment with owner registration. It keeps V1's per-asset
RAY index accounting and runs behind an EIP-2535 Diamond that governance can finalize permanently. It also takes over
two roles in the deployed Genesis system from the launch distributor: it is the activation registry's consumer and the
fee receiver's distributor. The full specification is in [`requirements.md`](../requirements.md),
[`design.md`](../design.md) and [`tasks.md`](../tasks.md).

## Trust boundary

The router reads:

- `ownerOf(id)` from the Statics Genesis collection;
- `multiplierBps(id)` and `activeConsumer()` from the activation registry;
- `activeDistributor()` and its fee attribution from the fee receiver.

It is called by:

- the activation registry, on every Operator transfer and activation (`onGenesisTransition`);
- the Genesis vault, around a credit recovery (`checkpointGenesisRecovery`, `accrueGenesisRecovery`);
- the fee receiver and the outgoing distributor, during a distributor handoff.

The transfer callback only records the transfer: it increments a per-Operator nonce and stores the time. It makes no
external call, settles nothing and takes no reentrancy lock, so its cost does not depend on the number of reward assets,
and a router call in progress cannot make an Operator transfer revert. Settlement happens later, when a registration is
next touched.

The registry calls the router without a gas cap or try/catch, so a broken callback would make every Operator transfer
revert. The callback has no external calls, so only a faulty cut could break it. Every cut is therefore rehearsed on a
fork with an Operator transfer before it executes.

The deployed Genesis contracts need no change. Their owner proposes the router for each role and the router accepts;
the accept functions are open to anyone because the Genesis contracts enforce the proposal.

## Governance and finalization

The constructor installs every facet and runs the one-time initializer in the deployment transaction. Authority goes
straight to the existing 24-hour router timelock, and may later move to a DAO; the deployer holds no power. Accounts
with `PROPOSER_ROLE` on that timelock can register reward assets and toggle deposits directly, as in V1. The role
lookup fails closed if authority ever moves to an account that does not implement AccessControl.

Until finalization the authority can upgrade facets through `diamondCut`. `finalize()` sets a permanent latch: every
later cut reverts and nothing else changes. The latch is checked in the shared cut library, so it also stops any other
facet that calls that library. After finalization the authority keeps asset management, surplus recovery, the
maturity delay, the Operator share of pool fees, the treasury and authority handover. It can renounce authority only
after finalization. Finalization is held back unless it becomes necessary.

Cuts can replace the loupe, `supportsInterface`, `diamondCut` and `finalize` but never remove them. Removing
`diamondCut` would stop upgrades while `finalized()` still reported false, and removing `finalize` would make
finalization, and with it renouncing authority, impossible.

The latch freezes whatever facets are installed when `finalize()` runs. Facet code can write the Diamond's storage
directly, so a facet installed before finalization could still change routing afterwards without going through the
library. Finalization therefore only freezes audited code if the installed facets are exactly the release build. The
deployment runbook checks this before `finalize()` executes.

The initializer takes the collection, the fee receiver, the treasury and the Operator share, and reads the registry,
vault, STATICS and WETH from the collection and fee receiver. These dependencies cannot change afterwards.

## Registration

Only the current owner can register an Operator, and only when:

- the owner is not the Genesis vault;
- the router is the registry's active consumer;
- the maturity delay (6 hours by default, adjustable from 1 hour to 14 days) has passed since the later of the
  Operator's last recorded transfer and the time the router accepted the consumer role.

Before it adds any weight, registration collects the pool fees waiting in the fee receiver, so a new registration
never shares in fees that built up before it. A registration stores the owner, the recorded nonce and the current
multiplier as its weight, and starts at the current index of every reward asset. A changed maturity delay applies only
to later registrations.

Registrations with the launch distributor do not carry over: every Operator registers again after the handoff.

## Validity and forfeiture

A registration is valid while:

- the stored owner is still `ownerOf`;
- the stored nonce equals the router's recorded nonce; and
- the live multiplier is not below the stored weight.

A sale, a sell-and-buy-back and a return to the vault all advance the nonce. The nonce stops advancing only if the
Genesis owner moves the consumer role away from the router. Registration then stops, and claims and syncs continue.
Meanwhile only the multiplier check catches a sell-and-buy-back: a transfer resets activation to the base multiplier
of 10,000, so a round trip of a registration whose stored weight is 10,000 goes undetected. If the role comes back,
every Operator matures again from that moment, because transfers in the gap were never recorded.

Claims, syncs and re-registration check validity before acting. Anyone can sync an Operator or a batch of up to 32. A
batch registration processes every stale entry before it creates any registration, so the batch never shares in the
forfeitures it triggers.

A stale registration is settled at its stored weight, every unclaimed amount is forfeited, its weight is removed and
the registration is deleted. That includes a borrower whose Operator the vault recovers after a credit default.
Forfeited value is indexed across the remaining registered weight; the forfeited Operator's checkpoint moves after that
index increase, so neither it nor its next registration shares in its own forfeiture. When no weight remains, the value
is held per asset and released into the index by the next deposit, pool-fee or recovery credit or forfeiture of that
asset, or by anyone calling `redistributeHeldForfeiture`. Registration itself does not release it.
Whoever is registered at that point receives all of it, which can be the first registrant after the weight reached
zero, including the next owner of a forfeited Operator.

Stale weight stays in `totalEffectiveWeight` until processed. Deposits never touch registrations: a stale
registration's share of later deposits is recovered and redistributed when it is processed.

A higher multiplier for the same owner is applied on sync after settling every asset at the old weight. Like
registration, the upgrade collects pool fees first; a call that upgrades several Operators collects once.

## Pool fees and credit recovery

The fee receiver collects the canonical STATICS/WETH pool's fees and attributes them to its active distributor.
Anyone can call `harvestGenesisFees()`, and registrations and weight upgrades do it automatically. It asks the fee
receiver to harvest (skipping a failed harvest), claims the router's STATICS and WETH, indexes the Operator share
(40% at deployment, the launch distributor's setting) across registered weight and sends the rest to the treasury.
While no Operator is registered, or for an asset that is not a registered reward asset taking deposits, everything
goes to the treasury. Changing the Operator share collects first, so fees that built up before the change keep the old
split.

When the vault takes back the Operator of a defaulted credit, it sends the router STATICS and reports it. The router
indexes the full amount for registered Operators, holding it while no weight is registered, and sends it to the
treasury only if STATICS is not a registered reward asset taking deposits. If the distributor role later moves on
while no Operator is registered, the fee receiver migrates the router's held STATICS to the successor; while Operators
are registered, the router releases it to them instead. The router accepts pending recovery only from the outgoing
distributor during a handoff to itself.

## Accounting

Each asset keeps V1's RAY index with a full-precision remainder, a `uint96` liability cap, exact-transfer checks on
every token movement, and a 64-asset cap with claim-only expiry:

- `setRewardAssetEnabled(asset, false)` stops deposits; claims continue.
- `deregisterRewardAsset(asset)` on a claim-only asset expires every remaining entitlement, including held
  forfeitures, frees its slot and forbids re-registering that address.
- `recoverSurplus` moves only balances above the asset's liability.

Pool fees and recoveries enter through the same path as deposits. `totalAdded = totalClaimed + liability +
expiredRewards` holds for every asset, where migrated recovery counts as claimed. Native ETH is rejected.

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
- registrations and upgrades collect pool fees; anyone can collect them in between;
- the next deposit releases held forfeitures.

Without a keeper, stale registrations wait until someone touches them. Their value is never lost, but it goes to whoever
is registered when they are processed. A keeper is still useful: syncing registered Operators after activations and
transfers keeps stored weights current and forfeitures prompt, and periodic `harvestGenesisFees()` calls keep pool fees
flowing between registrations. Monitor `transferTrackingAvailable()` and `genesisRecoveryReady()`: they turn false if
the consumer or distributor role moves away from the router.

## Gas

Registration, upgrade and forfeiture cost scales with the number of registered assets; deposits and claims do not.
On the live pool, collecting fees adds about 1.7M gas to a registration or upgrade, almost all of it the pool's own fee
collection. An Operator transfer costs about 133k with the router as consumer, against 290k with the launch
distributor. See the measurements in [`design.md`](../design.md#error-handling). At realistic asset counts a full batch
of 32 fits comfortably in one transaction; at the 64-asset cap, keepers size batches from the per-Operator cost.
