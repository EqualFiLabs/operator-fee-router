# Router Diamond fork rehearsal

This runner deploys the Router Diamond release onto a Robinhood Mainnet fork with the real deployment script and
finalizer, runs the Genesis Handoff against the deployed Genesis contracts, and then attacks the router with mined
transactions. Python orchestrates and `cast` sends every transaction. Nothing is broadcast upstream, and no deployed
contract's code or storage is replaced.

The V1 rehearsal in `scripts/mainnet-rehearsal/` covers the router already deployed and is unchanged.

## Running it

Load the private RPC configuration into the same shell first. The runner needs Python 3, Forge, cast, Anvil and the
repository submodules. RPC values never reach the output or the evidence.

```bash
scripts/diamond-rehearsal/run-all.sh
```

The run forks the provider's latest executable block and records its number and hash. `--block <height>` reproduces
an earlier anchor while the provider still serves it. `--seed` and `--steps` control the seeded sequence; a run needs
at least 160 steps, and committed source, to be complete. Anything less is labelled diagnostic. An occupied port is an
error; pass `--port <unused port>` rather than stopping another service.

The run prints its private evidence directory. After it finishes:

```bash
python3 scripts/diamond-rehearsal/verify.py <run directory>
python3 scripts/diamond-rehearsal/rehearse.py stop <run directory>
```

Stopping checks that the fork belongs to that run. A failed run keeps its fork and evidence for investigation;
running again starts a new run.

## Upgrade check

Every cut is rehearsed before it executes (runbook step 10):

```bash
python3 -I scripts/diamond-rehearsal/rehearse.py upgrade cut.json --manifest deployments/4663/operator-fee-router-diamond.json
```

`cut.json` describes the proposed cut:

```json
{
  "cuts": [{"artifact": "OperatorFacet", "action": "replace", "selectors": "artifact"}],
  "init": null,
  "calldata": "0x"
}
```

A facet is named by `artifact`, deployed on the fork from the checkout's build, or by `address`, already on chain. A
removal names neither. `selectors` is a list of signatures or selectors, or `"artifact"` for all of the artifact's
functions. `init` is null, an address or an artifact name.

With `--manifest`, the check uses the live Diamond recorded there; without it, it first deploys and hands off a fresh
router, as the full run does. It schedules the cut on the router timelock as its proposer, executes it after the
24-hour delay and then requires, through the upgraded router:

1. an Operator transfer to a fresh account;
2. that account registering the Operator after the maturity delay;
3. a WETH deposit;
4. swaps on the canonical pool and a fee collection;
5. a nonzero claim by the new owner;
6. the invariant audit.

It exits 0 when every step succeeds and 1 when one fails, naming the step. A cut that breaks the transfer callback
fails at the first step, because the activation registry calls the router on every Operator transfer.

## What a run does

| Phase | What it shows |
|---|---|
| Release deployment | The deployment script succeeds against the fork and creates exactly the ten release contracts, each equal to the build. The finalizer writes the final record from the mined receipt and refuses candidates with a changed share, Treasury, facet code hash or transaction. The pre-finalize check fails while the router lacks the Genesis roles. |
| Before the handoff | Registration, deposits and the role accept calls fail; fee collection moves nothing; the launch distributor cannot finalize; every role and authority function rejects strangers and the timelock's proposer. |
| Genesis Handoff | The runbook's five calls. The router holds both roles, tracking starts, the launch distributor cannot be proposed again and the pre-finalize check passes. |
| Registration | Maturity from the handoff, non-owners, approved operators, the vault (a recorded call), double and batch registration limits, duplicates and mixed owners. |
| Deposits and claims | Exact index math, zero amounts, unregistered assets, native value, unknown selectors, invalid receivers, batch claims with repeated entries. |
| Transfers | A sale and the seller's claim, a purchase just before a deposit, buying an unprocessed registration, a round trip caught by the nonce, a batch sync, a vault redemption and repurchase with real backing, and an activation just before a fee collection. |
| Pool fees | Real swaps on the canonical pool, exact splits, a late registrant sharing none of the earlier fees, share and Treasury changes through the timelock, and WETH taking no deposits. |
| Credit default | A real credit opened, the locked Operator unable to move, an early recovery refused, and the vault's recovery indexed for registered Operators while the borrower forfeits. |
| Hostile tokens | 19 decimals, fee-on-transfer in both directions, false returns, a token that re-enters the router on every transfer, a blocking token, the liability cap, donations and surplus recovery, claim-only assets and expiry. |
| Seeded sequence | Deposits, claims, sales, round trips, syncs, registrations, fee collections, time, donations, unauthorized calls and batch claims, with state kept between steps. |
| 64 assets (isolated) | The asset cap, and registration, forfeiture and claim gas at 64 assets. |
| Consumer away (isolated) | Registration stops while claims, deposits and fee collection continue; a sale is still caught; the documented base-weight round trip is not; maturity restarts when the role returns. |
| Distributor away (isolated) | With an Operator registered, held STATICS is released to it instead of migrating; the router cannot be proposed again. At zero weight, held STATICS migrates to a second release router under the live fee receiver. |
| Cuts (isolated) | Required selectors cannot be removed; the Diamond cannot be a facet; malformed cuts and a repeated initializer fail; an added facet fails the pre-finalize check until removed; the upgrade check passes a reviewed facet copy and fails a cut whose transfer callback reverts. |
| Authority (isolated) | Two-step handover and cancellation, the proposer path failing closed under an account without roles, maturity bounds, a hostile cut-library facet stopped by finalization, the knobs that survive finalization, and renouncing. |
| Coverage | Every selector the loupe reports, joined to successful transactions, committed nested calls and recorded reads. |

After every successful state change the run checks, for every registered asset, that the router's balance covers the
liability, that added equals claimed plus liability plus expired, that the surplus view is the balance above the
liability, that pending rewards and held forfeiture never exceed the liability, and that indexes never decrease.
Total Weight must equal the sum of all 5,555 Operators' weights. Every fee collection and recovery is checked
against its event and the Treasury's balance.

## Evidence

Each run writes, under the ignored `.rehearsal-results/` directory with owner-only permissions:

- the exported source, its build and the deployment records the tooling wrote;
- every transaction's receipt, transaction and call trace, labelled with its phase and branch;
- every check, read, recorded call, tool run and Anvil control call;
- gas observations, the seeded actions, selector coverage and the summary.

Do not commit generated evidence. The committed summary is in
[`docs/fork-rehearsal-results.md`](../../docs/fork-rehearsal-results.md).

## Boundaries

This is finite evidence at one block, not a proof. Impersonation does not check Safe signatures, signing hardware,
key custody or transaction ordering on the live chain. The launch distributor holds no pending recovery at current
blocks, and the rehearsal never writes a deployed contract's storage, so migrating pending recovery into the router
from the launch distributor is covered by the Foundry fork test instead; migration between two routers is rehearsed
here. Unit, fuzz, invariant and formal results are separate evidence.
