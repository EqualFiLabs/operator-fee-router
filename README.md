# Operator Fee Router

Standalone, multiplier-weighted ERC-20 reward routing for Statics Operator NFTs.

## Router Diamond (successor)

The Operator Fee Router Diamond pays only Operators whose current owner has registered them. It is an EIP-2535 Diamond
that governance can finalize permanently.

It takes over the launch distributor's two roles in the deployed Genesis system. As the activation registry's
consumer, it records a nonce for every Operator transfer and does nothing else during the transfer. As the fee
receiver's distributor, it splits the canonical pool's fees between registered Operators and the treasury, and it
receives STATICS the vault recovers from defaulted credit. It checks each registration lazily against the recorded
nonce, the owner and the activation multiplier, and forfeits stale registrations to the remaining registered weight.

- [Architecture](docs/diamond-architecture.md)
- [Deployment runbook](docs/diamond-deployment.md)
- Specification: [requirements](requirements.md), [design](design.md), [tasks](tasks.md)

Sources live under `src/diamond/` and tests under `test/diamond/`. Bonanza and Rooms keep the same contributor
interface. The rest of this document describes the deployed V1 router.

## Development

```bash
git submodule update --init --recursive
forge build
forge test
```

Solidity is pinned to 0.8.38 with the Cancun EVM target.

## V1 router

The router is intentionally independent from the Statics Diamond. It reads current ownership and activation state from
the canonical Operator contracts, maintains its own lazy-synchronized accounting, and never participates in Operator
transfer or activation callbacks.

See [the architecture document](docs/architecture.md) for the trust boundary, synchronization rules, forfeiture
accounting, and integration interface.

Deployment evidence is indexed by network under [`deployments/`](deployments/). The disposable Robinhood Testnet
Router used by the Statics Lottery is documented separately in
[`docs/robinhood-testnet.md`](docs/robinhood-testnet.md); it does not replace the production timelock model below.

### Reward integration

After a proposer of the dedicated router timelock registers an ERC-20 asset directly, contributors need no allowlist:

```solidity
IERC20(asset).approve(address(router), amount);
router.addRewards(asset, amount);
```

V1 supports exact-transfer, non-rebasing ERC-20 assets with at most 18 decimals, including upgradeable tokens.
Registration requires a valid `decimals()` response of 0 through 18. Reward assets should not have mutable
transfer fees, rebases, pauses, or blocklists. Each asset is capped at
`type(uint96).max` outstanding base units to keep the cumulative RAY index far from the `uint256` arithmetic boundary.
Wrap native revenue before adding it.

### Reward asset lifecycle

The governance Safe uses its existing timelock proposer role to register assets and toggle deposits directly. The
timelock itself can also perform these actions. Timelocked proposer grants and revocations also grant and revoke
cancellation authority. A proposer can renounce its own role immediately, which also removes its cancellation
authority; the sole proposer must retain its role until a successor has been granted authority.

- **Active:** deposits, claims, and settlement are available.
- **Claim-only:** `setRewardAssetEnabled(asset, false)` stops deposits while claims, settlement, and forfeiture
  redistribution continue. This state can last indefinitely, and the proposer can re-enable deposits.
- **Deregistered:** the timelock executes `deregisterRewardAsset(asset)` on a claim-only asset. All remaining reward
  liabilities expire, including unpaid rewards, queued forfeitures, and rounding dust. The token address cannot be
  registered again. Removal frees a slot and removes the asset from synchronization work.

To retire an asset, announce the intended claim cutoff, disable deposits, and schedule deregistration through the
existing timelock. Claims remain available until the deregistration transaction executes, even if the operation has
already become ready. There is no separate onchain deadline or additional waiting period. Cancel superseded operations
through the timelock; re-enabling deposits does not cancel a scheduled operation, although execution requires deposits
to be disabled again.

Deregistration moves no tokens. The remaining balance becomes surplus, recoverable only through a timelocked
`recoverSurplus` operation. Recovery retains the existing scheduling and batching rules, with no new post-deregistration
lock. Historical raw accounting records remain readable but are no longer claimable.

### Robinhood deployment

Deployment is deliberately split from bootstrap. Use an encrypted Foundry account whose public address matches
`OPERATOR_ROUTER_DEPLOYER`. Foundry handles signing through `--account`; the scripts read only the public address.
Load `ROBINHOOD_MAINNET` from the private RPC configuration, then deploy the router and its timelock:

```bash
export OPERATOR_ROUTER_DEPLOYER="<deployer-public-address>"
export OPERATOR_ROUTER_TIMELOCK_PROPOSER="<governance-safe-address>"
forge script script/DeployOperatorFeeRouter.s.sol:DeployOperatorFeeRouter \
  --account "<encrypted-account-name>" --sender "$OPERATOR_ROUTER_DEPLOYER" \
  --rpc-url "$ROBINHOOD_MAINNET" --broadcast
```

Enter the keystore password when Foundry prompts. The encrypted account must sign for the configured deployer;
providing a different account does not change the scripts' broadcast address. Omit `--broadcast` for simulation.

The simulation writes `deployments/4663/operator-fee-router.candidate.json`; it is not evidence of deployment.
After both deployment transactions confirm, use their transaction hashes to publish the final manifest:

```bash
bash script/finalize-router-deployment.sh "<timelock-transaction-hash>" "<router-transaction-hash>"
```

This command reads the network and checks successful creation receipts, contract addresses, creation inputs (including
constructor arguments), runtime code hashes, dependencies, delay, and governance roles before writing
`deployments/4663/operator-fee-router.json`. A failed check
leaves any previous final manifest intact. Load `ROBINHOOD_MAINNET` from the private RPC configuration first.
The finalizer accepts legacy flat Cast JSON and successful schema-version-1 envelopes used by Foundry 1.9.0.
Malformed, failed, or unsupported envelopes are rejected before the manifest is published.

Use the confirmed `router` address from that final manifest below, then initialize the router's records for all
5,555 existing Operators. The bootstrap script deploys no contracts and finalizes bootstrap to enable reward deposits
for registered assets.

```bash
export OPERATOR_FEE_ROUTER="<deployed-router-address>"
forge script script/BootstrapOperatorFeeRouter.s.sol:BootstrapOperatorFeeRouter \
  --account "<encrypted-account-name>" --sender "$OPERATOR_ROUTER_DEPLOYER" \
  --rpc-url "$ROBINHOOD_MAINNET" --broadcast
```

Bootstrap starts at the router's current `nextOperatorId`, so it can continue a partially initialized deployment;
an already-finalized router needs no further transactions. Successful completion leaves `nextOperatorId` at 5,556
and `bootstrapFinalized` true. Confirm both values on the network after the transactions have mined.
For an interrupted Foundry broadcast, reconcile its receipts and pending transactions before retrying; `--resume`
resubmits the saved transaction sequence without rerunning the script and requires its expected sender nonces.

Deployment requires `OPERATOR_ROUTER_DEPLOYER` and `OPERATOR_ROUTER_TIMELOCK_PROPOSER`. Bootstrap requires
`OPERATOR_ROUTER_DEPLOYER` and `OPERATOR_FEE_ROUTER`. Neither script reads a raw private-key environment variable. The proposer
should be a verified multisig or Governor; execution is intentionally open. Never commit private keys or RPC endpoints.
The script is chain-guarded to Robinhood chain ID 4663. Final deployment evidence uses confirmed transaction receipts
because EVM `block.number` is not the Robinhood L2 inclusion height.

Verify each deployed contract through Robinhood Blockscout using `forge verify-contract` with `--chain-id 4663`,
`--verifier blockscout`, and `--verifier-url https://robinhoodchain.blockscout.com/api/`.

### Validation

Foundry provides unit, fuzz, invariant, gas, and pinned-fork suites. GitHub Actions runs all 46 timelock, synchronization, lifecycle and Router Diamond Halmos
properties through the guarded runner, rejecting incomplete proofs. The [central formal verification summary](docs/formal-verification-results.md) documents the verification
commands, proof coverage, model bounds, and recorded outcomes for Halmos and Certora. Generated proof outputs stay
outside version control.

The full pinned 5,555-Operator lifecycle is enabled with `RUN_FULL_ROUTER_FORK=true` and requires
`ROBINHOOD_MAINNET`. Without the RPC, fork tests report as skipped rather than passing silently.

For receipt-backed Anvil and cast lifecycle, hostile-asset and stateful campaigns, see the
[mainnet fork rehearsal](scripts/mainnet-rehearsal/README.md) for V1 and the
[Router Diamond fork rehearsal](scripts/diamond-rehearsal/README.md), which also provides the upgrade check run before
every cut. Generated evidence remains private; the Router Diamond's results are summarized in
[docs/fork-rehearsal-results.md](docs/fork-rehearsal-results.md).
