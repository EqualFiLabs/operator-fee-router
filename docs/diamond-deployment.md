# Operator Fee Router Diamond deployment

This runbook deploys the Router Diamond on Robinhood Chain (chain ID 4663) with the existing 24-hour router timelock
as its authority. Each step gates the next. Stop at the first failure.

## Prerequisites

- Statics transfer tracking is live: the Statics Diamond exposes `genesisTransferState` and
  `genesisTransferTrackingStartedAt`, tracking has started, and the Statics Diamond is the activation registry's
  active consumer. The Statics Diamond must not call the router.
- The release commit is clean and tagged, and its CI run is green.
- `ROBINHOOD_MAINNET` is loaded from the private RPC configuration in the same shell. Never print it.
- An encrypted Foundry account whose public address is `OPERATOR_ROUTER_DEPLOYER`. The scripts read only public
  addresses.

## 1. Build and check metadata

```bash
forge build --force
bash scripts/check-metadata.sh
```

The check reads forge's configured output directory and must report nine artifacts with an IPFS metadata hash. A missing
or disabled metadata hash is a deployment blocker: fix the configuration and rebuild. Confirm that no profile,
environment variable or CLI flag overrides `bytecode_hash = "ipfs"` or `cbor_metadata = true`.

## 2. Retain verification inputs

For each of the nine contracts (the Diamond, the initializer and the seven facets), generate and keep the Standard JSON
input with `forge verify-contract --show-standard-json-input`. Record the compiler version (0.8.38+commit.1835d247),
EVM target, optimizer settings and release commit with them. Confirm that compiling each Standard JSON input
reproduces the release artifact's bytecode before broadcasting.

## 3. Rehearse on a fork

Run the deployment script against a local fork of the pinned mainnet state, with the Statics transfer-tracking
release applied on that fork. Then register a matured Operator, add a test reward, transfer the Operator and confirm
that the registration is forfeited. The env-gated fork tests in `test/diamond/fork/` cover the same flow against the
live collection, registry and vault.

## 4. Simulate, then broadcast

```bash
export OPERATOR_ROUTER_DEPLOYER="<deployer-public-address>"
export STATICS_DIAMOND="<statics-diamond-address>"
forge script script/DeployOperatorFeeRouterDiamond.s.sol:DeployOperatorFeeRouterDiamond \
  --account "<encrypted-account-name>" --sender "$OPERATOR_ROUTER_DEPLOYER" \
  --rpc-url "$ROBINHOOD_MAINNET"
```

The script refuses any chain but 4663 and any authority other than the recorded router timelock with its 24-hour
delay. It reads the deployment back through the Diamond (facet set, every selector, authority, dependencies, maturity
delay, an empty asset list, and `transferTrackingAvailable()`) before writing
`deployments/4663/operator-fee-router-diamond.candidate.json`. A candidate is not deployment evidence and carries no
block number; the finalizer takes it from the receipt. Add `--broadcast` once the simulation is clean.

## 5. Publish the final manifest

```bash
python3 -I script/finalize-diamond-deployment.py "<diamond-deployment-transaction-hash>"
```

Run it from the release checkout, after step 1's build. The finalizer:

- runs the metadata check on the nine release artifacts in forge's output directory;
- requires each facet's recorded selectors to be exactly its artifact's ABI;
- requires the creation transaction's input to equal the Diamond's release creation code followed by the constructor
  arguments rebuilt from the candidate (authority, cuts in order, initializer and initializer calldata), which binds
  the recorded initializer, facet addresses and dependencies to what the Diamond actually ran;
- requires all nine runtime codes to equal their release artifacts by name, and their code hashes to match the
  candidate;
- checks the receipt, the Diamond address, the installed facet set, every facet's selectors, the authority, the
  absence of a pending authority, the unfinalized state, the maturity delay, the dependencies and live transfer
  tracking.

Only then does it write `deployments/4663/operator-fee-router-diamond.json`. A failed check leaves any previous
manifest untouched.

## 6. Verify every contract

Verify all nine contracts on Robinhood Blockscout with `forge verify-contract --chain-id 4663 --verifier blockscout
--verifier-url https://robinhoodchain.blockscout.com/api/`. Each one must be a full match; a partial match does not
pass this gate. Do not register a reward asset, fund the router or point a contributor at it before every contract is
fully verified.

## 7. Configure and open

1. A timelock proposer registers the reward assets (for example USDG and WETH). Register only exact-transfer,
   non-rebasing ERC-20s whose issuer cannot burn or seize the router's balance and whose balances cannot move
   through a second address. Confirm whether USDG's issuer can wipe a frozen holder's balance, and record the decision.
2. At least one Operator owner registers a matured Operator, so `totalEffectiveWeight()` is nonzero.
3. Repoint Bonanza and Rooms to the Diamond through their own governance. Bonanza's BONANZA reward asset also needs
   the router approved as a BONANZA consumer.

## 8. Finalize

`finalize()` is irreversible and is scheduled through the 24-hour timelock. Finalize only when:

- the release has run in production long enough to trust it, with no pending fix;
- the Statics consumer arrangement is settled, because dependency addresses cannot change afterwards;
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
- the dependencies to match the manifest, and transfer tracking to be available.

Facets are matched by code, not address, so a reviewed upgrade before finalization passes when the checkout is that
upgrade's release. Then:

1. Run the check before scheduling `finalize()`.
2. Review every `DiamondCut` event since deployment, including each initializer. The loupe cannot show routing that
   an initializer wrote straight into storage.
3. Confirm that the timelock holds no other pending operation that targets the Diamond, so nothing can execute
   between the check and `finalize()`.
4. Run the check again immediately before executing `finalize()`. Do not execute it if either check fails.

After finalization the timelock keeps asset management, surplus recovery, the maturity delay and authority handover.

## 9. Operate

- Monitor `transferTrackingAvailable()`. It turns false if the Statics view stops answering or Statics stops being the
  registry's active consumer; while it is false, new registrations revert and a round trip of a base-weight
  registration goes undetected.
- A keeper is optional. If one runs, it syncs registered Operators after activations and transfers.
