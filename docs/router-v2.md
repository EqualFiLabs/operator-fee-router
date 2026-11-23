# Operator Fee Router V2

V2 uses the Statics Diamond's Genesis transition callback to update rewards when ownership or tier changes.
The Diamond must be the activation registry's active consumer and the NFT's bound protocol.
It tracks a per-ID nonce and timestamp for ownership changes. V2 pins the tracking start time and
requires a reciprocal binding before bootstrap, indexing, enrollment or claims.

An ownership change removes that ID's weight and applies the existing forfeiture rules before
the NFT changes owner. A non-vault holder can enroll through permissionless `syncOperator(id)`
or a claim once the chain timestamp advances. Enrollment starts at the current indexes.
`operatorEligibility(id)` reports the first eligible timestamp and whether weight is enrolled.
The vault has zero weight. A tier upgrade applies prospectively to enrolled NFTs and preserves
the waiting period for unenrolled NFTs. Deposits use the exact enrolled weight at execution.

V2 supports four registered ERC-20s including claim-only assets. The hook performs only storage
accounting and is atomic with the Genesis transition. A failing hook stops that transition.
Existing ownership, claim, contribution and asset-management selectors remain available.

## Cutover

1. Complete the Statics Genesis handoff with transfer tracking installed and verify the deployed
   Diamond, facets and role bindings.
2. Dry-run `DeployOperatorFeeRouterV2.s.sol` against chain 4663 with
   `OPERATOR_ROUTER_DEPLOYER` and `OPERATOR_ROUTER_GENESIS_DIAMOND`. The script uses the
   recorded Router timelock and verifies its code hash, delay floor and proposer.
3. Before signing, check the effective compiler settings, creation arguments and the exact bytecode
   artifacts for an embedded IPFS hash and CBOR trailer. Preserve the compiler inputs and obtain
   full-match verification after deployment and before binding or bootstrap.
4. Bind V2 through Diamond governance, advance past the tracking start timestamp, and bootstrap in
   batches of up to 100. Once finalized, reconcile the total against owner, nonce and enrolled weight
   reads at a fixed block. Register the approved reward assets through existing Router governance.
5. Configure future game rounds to use V2. Verify that no open rounds or pending game revenue
   still point at V1 and that all V1 balances and recorded liabilities are reconciled before
   disabling its deposits. Resolve any V1 obligations before proceeding with an empty cutover.

The bound Diamond continues driving transitions while V2 is funded. Loss of the consumer or binding
stops reward operations. A funded retirement or a change to the tracking source requires its own
reviewed accounting and governance procedure.
