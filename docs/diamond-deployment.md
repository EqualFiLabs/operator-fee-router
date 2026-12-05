# Operator Fee Router Diamond deployment

This runbook deploys the Router Diamond on Robinhood Chain (chain ID 4663) with the existing 24-hour router timelock
as its authority, then moves the Genesis consumer and distributor roles to it. Each step gates the next. Stop at the
first failure.

## Prerequisites

- The deployed Genesis contracts are unchanged: the collection, activation registry, vault, fee receiver, launch
  distributor, STATICS and WETH recorded in `script/DeployOperatorFeeRouterDiamond.s.sol`. The launch distributor
  holds both roles.
- The release commit is clean and tagged, and its CI run is green.
- `ROBINHOOD_MAINNET` is loaded from the private RPC configuration in the same shell. Never print it.
- An encrypted Foundry account whose public address is `OPERATOR_ROUTER_DEPLOYER`. The scripts read only public
  addresses.

## 1. Build and check metadata

```bash
forge build --force
bash scripts/check-metadata.sh
```

The check reads forge's configured output directory and must report ten artifacts with an IPFS metadata hash. A missing
or disabled metadata hash is a deployment blocker: fix the configuration and rebuild. Confirm that no profile,
environment variable or CLI flag overrides `bytecode_hash = "ipfs"` or `cbor_metadata = true`.

## 2. Retain verification inputs

For each of the ten contracts (the Diamond, the initializer and the eight facets), generate and keep the Standard JSON
input with `forge verify-contract --show-standard-json-input`. Record the compiler version (0.8.38+commit.1835d247),
EVM target, optimizer settings and release commit with them. Confirm that compiling each Standard JSON input
reproduces the release artifact's bytecode before broadcasting.

## 3. Rehearse on a fork

```bash
forge test --match-contract RouterGenesisHandoffForkTest -vv
```

The fork tests deploy through the real script at a pinned block and run the whole Genesis Handoff against the deployed
contracts: role acceptance, launch-reward finalization, sales and returns to the vault, activations, fees from real
swaps and a credit default with recovery.

Then run the adversarial fork rehearsal from the clean release commit, on a fork of the current block:

```bash
scripts/diamond-rehearsal/run-all.sh
python3 scripts/diamond-rehearsal/verify.py <run directory>
```

It deploys with this step's script and step 5's finalizer, runs step 8's handoff and attacks the result with mined
transactions; see [`scripts/diamond-rehearsal/README.md`](../scripts/diamond-rehearsal/README.md). The run must report
`complete` and the offline check must pass. Stop its fork afterwards with `rehearse.py stop <run directory>`.

## 4. Simulate, then broadcast

```bash
export OPERATOR_ROUTER_DEPLOYER="<deployer-public-address>"
forge script script/DeployOperatorFeeRouterDiamond.s.sol:DeployOperatorFeeRouterDiamond \
  --account "<encrypted-account-name>" --sender "$OPERATOR_ROUTER_DEPLOYER" \
  --rpc-url "$ROBINHOOD_MAINNET"
```

The script refuses any chain but 4663 and any authority other than the recorded router timelock with its 24-hour
delay. It reads the deployment back through the Diamond (facet set, every selector, authority, dependencies, treasury,
Operator share, maturity delay, an empty asset list and zero weight) before writing
`deployments/4663/operator-fee-router-diamond.candidate.json`. A candidate is not deployment evidence and carries no
block number; the finalizer takes it from the receipt. Add `--broadcast` once the simulation is clean.

## 5. Publish the final manifest

```bash
python3 -I script/finalize-diamond-deployment.py "<diamond-deployment-transaction-hash>"
```

Run it from the release checkout, after step 1's build. The finalizer:

- runs the metadata check on the ten release artifacts in forge's output directory;
- requires each facet's recorded selectors to be exactly its artifact's ABI;
- requires the creation transaction's input to equal the Diamond's release creation code followed by the constructor
  arguments rebuilt from the candidate (authority, cuts in order, initializer and initializer calldata), which binds
  the recorded initializer, facet addresses, collection, fee receiver, treasury and share to what the Diamond actually
  ran;
- requires all ten runtime codes to equal their release artifacts by name, and their code hashes to match the
  candidate;
- checks the receipt, the Diamond address, the installed facet set, every facet's selectors, the authority, the
  absence of a pending authority, the unfinalized state, the maturity delay, the dependencies, the treasury and the
  Operator share.

Only then does it write `deployments/4663/operator-fee-router-diamond.json`. A failed check leaves any previous
manifest untouched. The Genesis roles move later, so this step does not check them.

## 6. Verify every contract

Verify all ten contracts on Robinhood Blockscout with `forge verify-contract --chain-id 4663 --verifier blockscout
--verifier-url https://robinhoodchain.blockscout.com/api/`. Each one must be a full match; a partial match does not
pass this gate. Do not register a reward asset, hand over a Genesis role, fund the router or point a contributor at it
before every contract is fully verified.

## 7. Register the Genesis reward assets

A timelock proposer registers STATICS and WETH as reward assets. Without them the router sends every pool fee and
recovery to the treasury.

## 8. Genesis Handoff

The Genesis owner and the router run five calls, in order. They can go in one multisig batch, with the two router calls
made by any account:

1. Genesis owner: `feeReceiver.proposeDistributor(router)`.
2. Anyone: `router.acceptGenesisDistributorRole()`. The fee receiver harvests a last time for the launch distributor
   and migrates its pending recovery to the router.
3. Genesis owner: `launchDistributor.finalizeLaunchRewards()`. Launch registrants keep claiming there.
4. Genesis owner: `activationRegistry.proposeConsumer(router)`.
5. Anyone: `router.acceptGenesisConsumerRole()`. This starts tracking.

Then check that `transferTrackingAvailable()` and `genesisRecoveryReady()` are both true.

The fee receiver activates each distributor only once, so a router that loses the distributor role cannot regain it.
Until the first Operators mature, 6 hours after step 5, every pool fee goes to the treasury.

## 9. Open

1. Register any other reward assets (for example USDG). Register only exact-transfer, non-rebasing ERC-20s whose
   issuer cannot burn or seize the router's balance and whose balances cannot move through a second address. Confirm
   whether USDG's issuer can wipe a frozen holder's balance, and record the decision.
2. At least one Operator owner registers a matured Operator, so `totalEffectiveWeight()` is nonzero. Launch
   distributor registrations do not carry over.
3. Repoint Bonanza and Rooms to the Diamond through their own governance. Bonanza's BONANZA reward asset also needs
   the router approved as a BONANZA consumer.

## 10. Upgrades

Every cut goes through the 24-hour timelock. Describe the cut in a JSON file and run the upgrade check from the
checkout of the upgrade's release:

```bash
python3 -I scripts/diamond-rehearsal/rehearse.py upgrade cut.json --manifest deployments/4663/operator-fee-router-diamond.json
```

It executes the cut through the timelock on a fork of the current block, then requires an Operator transfer, a
registration, a deposit, a fee collection and a claim to succeed through the upgraded router. Schedule the cut only if
it exits 0, and run it again before executing, because the chain moves during the delay. The activation registry calls
the router on every Operator transfer without a gas cap, so a cut that breaks `onGenesisTransition` would make every
Operator transfer revert; the check fails such a cut at its first step.

## 11. Finalize

`finalize()` is irreversible and is scheduled through the 24-hour timelock. It is held back unless it becomes
necessary. Finalize only when:

- the release has run in production long enough to trust it, with no pending fix;
- the router holds both Genesis roles;
- formal and invariant results for the deployed commit are recorded;
- the live Diamond is exactly the release build, as checked below.

The latch freezes whatever facets are installed when it is set, and facet code can write the Diamond's storage
directly. Check the live Diamond from the checkout of the release being finalized, after `forge build`:

```bash
python3 -I script/finalize-diamond-deployment.py --before-finalize
```

The check writes nothing. It reads `deployments/4663/operator-fee-router-diamond.json` (or the path given), runs the
metadata check on the release artifacts and requires:

- the Diamond's code hash to match the manifest, and the router to be unfinalized;
- every installed facet's runtime code to equal a distinct release facet, and every release facet to be installed;
- the loupe to route exactly each facet's release selectors to that facet;
- the dependencies to match the manifest, and the router to hold both the consumer and distributor roles.

The treasury and Operator share are governance settings and may have changed since deployment. Facets are matched by
code, not address, so a reviewed upgrade before finalization passes when the checkout is that upgrade's release. Then:

1. Run the check before scheduling `finalize()`.
2. Review every `DiamondCut` event since deployment, including each initializer. The loupe cannot show routing that
   an initializer wrote straight into storage.
3. Confirm that the timelock holds no other pending operation that targets the Diamond, so nothing can execute
   between the check and `finalize()`.
4. Run the check again immediately before executing `finalize()`. Do not execute it if either check fails.

After finalization the timelock keeps asset management, surplus recovery, the maturity delay, the Operator share, the
treasury and authority handover.

## 12. Operate

- Monitor `transferTrackingAvailable()` and `genesisRecoveryReady()`. Either turns false if the Genesis owner moves a
  role away. While the router is not the consumer, new registrations revert and a round trip of a base-weight
  registration goes undetected; if the role returns, every Operator matures again.
- A keeper is optional. If one runs, it syncs registered Operators after activations and transfers, and calls
  `harvestGenesisFees()` periodically.
