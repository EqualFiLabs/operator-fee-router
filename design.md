# Design Document: Operator Fee Router Diamond

## Overview

The Operator Fee Router Diamond keeps V1's per-asset RAY index accounting and puts it behind an EIP-2535 Diamond that
can be finalized irreversibly. It replaces V1's automatic enrolment with owner registration that is checked lazily, and
it takes over two roles in the deployed Genesis system from the Launch Distributor.

As the Activation Registry's consumer, the router is called on every Operator transfer. The callback only records a
per-Operator nonce and time. A registration stores the owner, that nonce and the Weight at the time of registration.
Any later touch (claim, sync or re-registration) compares that snapshot with live state. A mismatch forfeits the
registration's unclaimed rewards to the remaining registered Weight.

As the Fee Receiver's distributor, the router collects the canonical STATICS pool's fees, indexes the Operator Share
for registered Operators and sends the rest to the Treasury. The Operator Vault treats the same distributor as its
recovery distributor, so STATICS recovered from defaulted credit is indexed for registered Operators too.

The deployed Genesis contracts need no change: their owner proposes the router for each role, and the router accepts.

### Key Design Decisions

1. **Constructor-time cut, no deployer admin.** The Diamond constructor installs all facets and runs the initializer in
   the deployment transaction. Authority goes straight to the router timelock, so no account exists that could
   configure the Diamond outside the timelock (Req 1, 3).
2. **Finalization is a storage latch.** `finalize()` sets `cutsDisabled`. The shared cut logic,
   `LibDiamond.diamondCut`, checks the latch before any change, so neither `diamondCut` nor another facet calling that
   logic can cut afterwards, and no code path clears it. Facet code can still write the Diamond's storage directly, so
   the latch only freezes audited code if the installed facets are the release build; that is checked before
   `finalize()` executes (Req 2, 19.7). Finalization is held back unless it is required; until then every cut follows
   the fork rehearsal in Req 19.8.
3. **Authority is the existing router timelock, later a DAO.** Its 24-hour delay applies to cuts, finalization,
   deregistration, surplus recovery, and Maturity Delay, Operator Share and Treasury changes. Accounts holding
   `PROPOSER_ROLE` on that timelock act as Asset Managers, as in V1. If authority later moves to a non-AccessControl
   account, the role lookup fails closed (Req 4, 12, 13, 20.7).
4. **The router records transfers itself, and the callback does nothing else.** The registry calls the router on every
   owner-changing transfer and every activation. The callback increments a nonce and stores the time. It makes no
   external call, settles nothing and takes no lock, so its cost does not grow with the number of reward assets, and a
   router call in progress cannot make an Operator transfer revert. Settlement stays lazy (Req 7, 18).
5. **Validity is checked against the router's own record.** Validity is a pure function of the stored snapshot, the
   recorded nonce and two live reads: `ownerOf` and `multiplierBps`. The only degraded state left is the Genesis
   Owner moving the Consumer Role away. Registration then stops, and claims continue (Req 7.1, 14).
6. **Dependencies are read, not configured.** Initialization takes the collection and the Fee Receiver and reads the
   registry, vault, STATICS and Numeraire from them, so the recorded addresses cannot disagree with the deployed
   Genesis system. It runs no other checks (Req 3).
7. **Fees are collected before Weight grows.** Pool fees wait in the Fee Receiver until someone harvests. Registration
   and weight upgrades harvest and split them first, so new Weight never shares in fees that built up before it. A batch
   collects once. On the live pool a harvest costs about 1.7M gas, the same work the Launch Distributor does on every
   registration today (Req 6.10, 9.4, 20.3).
8. **Genesis value enters through the deposit path.** Indexed Genesis Fees and Credit Recoveries go through
   `LibRewards.credit`, which applies the deposit's liability cap and then `LibRewards.distribute`. They inherit the
   Held Forfeiture at zero Weight and the conservation rule. Like deposits, they skip an asset whose deposits are
   disabled: a claim-only asset takes no new value, which its deregistration would only expire (Req 11, 20.5, 20.6,
   21.4).
9. **Role acceptance is open to anyone.** The Activation Registry and Fee Receiver let only their owner propose a
   consumer or distributor, and only the proposed contract accept. The router's accept functions therefore need no
   access control of their own (Req 18.5, 20.1).
10. **Stale Weight stays in Total Weight until processed.** Deposits never touch registrations. The stale share of each
    deposit is recovered and redistributed when the registration is processed (Req 5.7, 7.5, 8).
11. **One distribution path.** Deposits, Genesis credits, forfeitures and held-forfeiture flushes all go through
    `LibRewards.distribute`, which also absorbs any Held Forfeiture. This gives one place for index math and one carry
    rule (Req 5.6, 8.2, 8.3, 8.6, 11.3).
12. **V1 math is reused unchanged:**
    - `LibIndexMath.indexDelta`;
    - the `mulDiv`/`mulmod` settlement delta;
    - exact-transfer balance checks;
    - the `uint96` liability cap;
    - the 64-asset cap and the decimals ≤ 18 limit.

    These already have V1 test and formal coverage (Req 4, 5, 11, 17).
13. **Facets split by role, logic in internal libraries.** Facets are thin entry points. Shared state transitions live in
    libraries, so a fix before Finalization replaces logic consistently and every facet stays under 24 KB.
14. **ERC-7201 namespaces, append-only.** There are two namespaces, Diamond and router. Upgrades before Finalization
    may only append fields (Req 1.2).
15. **V1 sources stay frozen.** New code lives under `src/diamond/`. V1 files stay byte-for-byte unchanged, apart from
    the shared, unmodified `LibIndexMath` import.
16. **Metadata is always embedded.** `foundry.toml` switches to `bytecode_hash = "ipfs"` and `cbor_metadata = true`. A
    check script rejects any release artifact without the CBOR/IPFS trailer (Req 19). V1 deployment records remain
    tied to the commit and settings they pin.

## Architecture

```mermaid
flowchart LR
  subgraph Contributors
    B[Bonanza Diamond]
    R[Rooms]
  end
  subgraph Router["Router Diamond (one address, all state + tokens)"]
    F[fallback → selector lookup → delegatecall]
    CF[DiamondCutFacet]
    LF[DiamondLoupeFacet]
    GF[GovernanceFacet]
    AF[RewardAssetFacet]
    DF[RewardDepositFacet]
    OF[OperatorFacet]
    VF[RouterViewFacet]
    GEN[GenesisFacet]
  end
  subgraph Genesis["Deployed Genesis system"]
    NFT[Operator Collection<br/>ownerOf]
    REG[Activation Registry<br/>multiplierBps, activeConsumer]
    FR[Fee Receiver<br/>harvest, claimDistributorFees]
    V[Operator Vault<br/>credit recovery]
  end
  TL[Authority: router timelock, later a DAO] -->|cuts, configuration| GF & CF & AF & GEN
  B & R -->|addRewards| DF
  Holder -->|register / claim| OF
  Keeper -->|syncOperators, harvestGenesisFees| OF & GEN
  OF -. view reads .-> NFT & REG
  OF & GEN -->|harvest, claim| FR
  NFT -->|transfer hook| REG -->|onGenesisTransition| GEN
  V -->|checkpoint, accrue recovery| GEN
  FR -->|migrate pending recovery| GEN
  GEN -->|non-Operator share| T[Treasury]
```

Operator transfers reach the router only through the registry's callback, which records the transfer and returns.
Everything else the router does happens when a holder, keeper, contributor or Genesis contract calls it.

**Router lifecycle:**

```mermaid
stateDiagram-v2
  [*] --> Upgradeable: constructor (cuts + init)
  Upgradeable --> Upgradeable: diamondCut (authority, 24h, fork-rehearsed)
  Upgradeable --> Finalized: finalize() (authority, 24h), only if required
  Finalized --> Finalized: asset mgmt, surplus, maturity, share, treasury, authority handover
  Finalized --> Ownerless: renounceAuthority()
```

**Registration lifecycle for one Operator:**

```mermaid
stateDiagram-v2
  [*] --> None
  None --> Valid: registerOperator (owner, matured, not vault, router is consumer)
  Valid --> Valid: sync with higher multiplier (fees collected, Weight raised)
  Valid --> Stale: transfer / round trip / vault recovery / multiplier drop (detected lazily)
  Stale --> None: sync or claim (forfeit + delete)
  Stale --> Valid: registerOperator by new owner (forfeit, then register)
```

**Transfer callback:**

```mermaid
sequenceDiagram
  participant NFT as Collection
  participant REG as Registry
  participant GEN as GenesisFacet
  NFT->>REG: onGenesisTransfer(id, from, to)
  REG->>GEN: onGenesisTransition(id, from, to, m, m')
  alt from != to
    GEN->>GEN: nonce += 1, lastTransferAt = now
  else activation
    GEN->>GEN: nothing
  end
```

**Registration with fee collection:**

```mermaid
sequenceDiagram
  participant H as Holder
  participant OF as OperatorFacet
  participant REG as Registry
  participant NFT as Collection
  participant FR as Fee Receiver
  H->>OF: registerOperator(id)
  OF->>REG: activeConsumer() == router
  OF->>NFT: ownerOf(id) == caller, != vault
  OF->>OF: now ≥ max(lastTransferAt, trackingStart) + maturity
  OF->>FR: harvest() [try, while router is distributor]
  OF->>FR: claimDistributorFees(STATICS), claimDistributorFees(numeraire)
  OF->>OF: index the Operator Share at the current Weight, rest to treasury
  OF->>OF: create registration at the new index
```

**Claim with lazy validation:**

```mermaid
sequenceDiagram
  participant H as Holder
  participant OF as OperatorFacet
  participant NFT as Collection
  participant REG as Registry
  H->>OF: claimOperatorRewards(id, asset, to)
  OF->>NFT: ownerOf(id)
  OF->>OF: recorded nonce == stored nonce
  OF->>REG: multiplierBps(id)
  alt stale
    OF->>OF: forfeit all assets, delete registration
    OF-->>H: 0
  else valid
    OF->>OF: if multiplier is higher: collect fees, raise Weight
    OF->>OF: settle asset
    OF->>H: exact transfer
  end
```

**Genesis Handoff** (Req 22):

```mermaid
sequenceDiagram
  participant O as Genesis Owner
  participant FR as Fee Receiver
  participant LD as Launch Distributor
  participant RT as Router
  participant REG as Registry
  O->>FR: proposeDistributor(router)
  RT->>FR: acceptDistributor() via acceptGenesisDistributorRole (anyone)
  FR->>LD: harvest to LD, then migratePendingGenesisRecovery(router)
  LD->>RT: STATICS + acceptPendingGenesisRecovery(amount)
  O->>LD: finalizeLaunchRewards()
  O->>REG: proposeConsumer(router)
  RT->>REG: acceptConsumer() via acceptGenesisConsumerRole (anyone): Tracking Start
```

## Components and Interfaces

All files are new unless marked otherwise.

### `src/diamond/OperatorFeeRouterDiamond.sol`

```solidity
constructor(address authority, FacetCut[] memory cuts, address init, bytes memory initData);
receive() external payable;   // reverts NativeAssetUnsupported (Req 12.3)
fallback() external payable;  // reverts if msg.value != 0; FunctionNotFound for unknown selectors
```

### `DiamondCutFacet`

```solidity
function diamondCut(FacetCut[] calldata cuts, address init, bytes calldata data) external; // authority; reverts CutsDisabled after finalize
```

- Add and Replace reject the Diamond's own address (`DiamondCannotBeFacet`): the fallback would call itself until it
  ran out of gas, and no later cut could run. (Req 1.6)
- Remove rejects the four loupe selectors, `supportsInterface`, `diamondCut` and `finalize` (`SelectorRequired`).
  The ERC-165 IDs registered at initialization stay accurate. Removing `diamondCut` would stop upgrades while
  `finalized()` still reported false, and removing `finalize` would make finalization and renouncing authority
  impossible. Replace is allowed. (Req 1.7)
- The latch check lives in `LibDiamond.diamondCut`, not in the facet, so it also covers any facet that calls the
  library. (Req 2.8)

### `DiamondLoupeFacet`

```solidity
function facets() external view returns (Facet[] memory);
function facetFunctionSelectors(address facet) external view returns (bytes4[] memory);
function facetAddresses() external view returns (address[] memory);
function facetAddress(bytes4 selector) external view returns (address);
function supportsInterface(bytes4 interfaceId) external view returns (bool);
```

### `GovernanceFacet` (Req 1.5, 2, 13)

```solidity
function authority() external view returns (address);
function pendingAuthority() external view returns (address);
function nominateAuthority(address nominee) external;      // authority; nominee != 0, != this
function cancelAuthorityTransfer() external;               // authority
function acceptAuthority() external;                       // nominee only
function renounceAuthority() external;                     // authority; only when finalized
function finalize() external;                              // authority; reverts AlreadyFinalized
function finalized() external view returns (bool);
function setMaturityDelay(uint64 delay) external;          // authority; 1 hours ≤ delay ≤ 14 days
function maturityDelay() external view returns (uint64);
```

### `RewardAssetFacet` (Req 4, 12)

```solidity
function registerRewardAsset(address asset) external;                        // asset manager
function setRewardAssetEnabled(address asset, bool enabled) external;        // asset manager
function deregisterRewardAsset(address asset) external;                      // authority; deposits disabled
function recoverSurplus(address asset, address receiver, uint256 amount) external; // authority
function isRewardAsset(address asset) external view returns (bool);
function rewardAssetEnabled(address asset) external view returns (bool);
function isRewardAssetDeregistered(address asset) external view returns (bool);
function expiredRewards(address asset) external view returns (uint256);
function rewardAssetCount() external view returns (uint256);
function rewardAssetAt(uint256 index) external view returns (address);
function rewardAssets() external view returns (address[] memory);
function rewardBook(address asset) external view returns (RewardBook memory);
function heldForfeiture(address asset) external view returns (uint256 amount, uint256 remainderRay);
function availableSurplus(address asset) external view returns (uint256);
```

### `RewardDepositFacet` (Req 5, 8.6, 15)

```solidity
function addRewards(address asset, uint256 amount) external;
function redistributeHeldForfeiture(address asset) external returns (uint256 amount, uint256 remainderRay);
function bootstrapFinalized() external view returns (bool);   // true once initialized
function totalEffectiveWeight() external view returns (uint256);
```

### `OperatorFacet` (Req 6–10)

```solidity
enum SyncResult { NotRegistered, Unchanged, Upgraded, Forfeited }

function registerOperator(uint256 operatorId) external;
function registerOperators(uint256[] calldata operatorIds) external;             // ≤ MAX_OPERATOR_BATCH
function syncOperator(uint256 operatorId) external returns (SyncResult);
function syncOperators(uint256[] calldata operatorIds) external returns (SyncResult[] memory); // ≤ MAX_OPERATOR_BATCH
function claimOperatorRewards(uint256 operatorId, address asset, address receiver) external returns (uint256);
function claimOperatorRewardsBatch(uint256[] calldata operatorIds, address[] calldata assets, address receiver)
    external returns (uint256[] memory amountsPerAsset);                         // ≤ MAX_OPERATOR_BATCH ops
```

- **Batch registration:**
  - Checks every entry and processes each Stale Registration first, then collects Genesis Fees once, then creates all
    the Registrations.
  - Forfeitures and fees the batch triggers go only to Registrations that existed before it.
  - A repeated ID reverts with `AlreadyRegistered`.
- **Upgrades:** the first Weight upgrade in a call collects Genesis Fees; later upgrades in the same call skip it.
  Nothing reaches the router's fee attribution between them.
- **Single claim:**
  - A stale registration is processed and the call returns 0 without reverting.
  - On a valid registration, the caller must be the stored owner. A zero amount reverts with `NoRewards`.
- **Batch claim:**
  - Processes and skips stale entries.
  - Requires the caller to own every valid entry.
  - Totals each asset and makes one exact transfer per asset. It never reverts on zero.

### `GenesisFacet` (Req 18, 20, 21)

```solidity
// Activation Registry consumer
function onGenesisTransition(uint256 id, address previousOwner, address nextOwner, uint16, uint16) external; // registry only; no lock
function acceptGenesisConsumerRole() external;                    // anyone; registry enforces the proposal; sets Tracking Start
function genesisTransferState(uint256 id) external view returns (uint64 nonce, uint64 lastTransferAt);
function genesisTransferTrackingStartedAt() external view returns (uint64);

// Fee Receiver distributor
function acceptGenesisDistributorRole() external;                 // anyone; fee receiver enforces the proposal; no lock
function harvestGenesisFees() external returns (uint256 staticsAmount, uint256 numeraireAmount); // anyone
function setGenesisRewardShareBps(uint16 shareBps) external;      // authority; ≤ 10_000; collects first
function setGenesisTreasury(address treasury) external;           // authority; != 0, != this
function genesisRewardShareBps() external view returns (uint16);
function genesisTreasury() external view returns (address);

// Recovery distributor, as the Operator Vault and Fee Receiver call it
function checkpointGenesisRecovery(uint256 id, address expectedOwner) external view;  // vault only; no state
function accrueGenesisRecovery(uint256 amount) external;          // vault only
function acceptPendingGenesisRecovery(uint256 amount) external;   // active distributor, while this router is pending
function migratePendingGenesisRecovery(address successor) external returns (uint256 amount); // fee receiver only
function genesisRecoveryVault() external view returns (address);
function genesisRecoveryAsset() external view returns (address);  // STATICS
function genesisRecoveryReady() external view returns (bool);     // router is the active distributor
function pendingGenesisRecovery() external view returns (uint256); // what a handoff would migrate
```

`acceptGenesisDistributorRole` takes no reentrancy lock because the Fee Receiver migrates the outgoing distributor's
pending recovery into `acceptPendingGenesisRecovery` during the same call. That call is accepted only from the Fee
Receiver's active distributor while this router is its pending distributor, which holds only inside the handoff: the
Fee Receiver clears the pending distributor after the migration. `onGenesisTransition` takes no lock so that an Operator
transfer made while a router call is open never fails.

### `RouterViewFacet` (Req 3, 7.5, 14.3, 16)

```solidity
enum RegistrationStatus { None, Valid, Stale }

function registrationOf(uint256 id) external view returns (address owner, uint64 nonce, uint16 weight);
function registrationStatus(uint256 id) external view returns (RegistrationStatus);
function effectiveWeight(uint256 id) external view returns (uint256);
function eligibleAt(uint256 id) external view returns (uint64);           // 0 while registration is closed
function pendingOperatorRewards(uint256 id, address asset) external view returns (uint256); // 0 unless Valid
function pendingOperatorRewardsAll(uint256 id) external view returns (address[] memory, uint256[] memory);
function transferTrackingAvailable() external view returns (bool);         // Tracking Start set and router is consumer
function operatorCollection() external view returns (address);
function activationRegistry() external view returns (address);
function operatorVault() external view returns (address);
function feeReceiver() external view returns (address);
// constants: RAY, COLLECTION_SIZE, MAX_REWARD_ASSETS (64), MAX_REWARD_ASSET_DECIMALS (18),
// MAX_OUTSTANDING_REWARD_UNITS (uint96 max), MIN/MAX_MULTIPLIER_BPS, MIN/MAX_MATURITY_DELAY, MAX_OPERATOR_BATCH (32)
```

### `src/diamond/init/OperatorFeeRouterInit.sol` (Req 3)

```solidity
struct InitParams { address operatorCollection; address feeReceiver; address treasury; uint16 genesisRewardShareBps; }
function initialize(InitParams calldata p) external; // delegatecalled once; reverts AlreadyInitialized
```

The initializer:

- requires a Treasury other than the zero address and the Diamond, and an Operator Share of at most 10,000 basis
  points;
- stores the collection and Fee Receiver, and reads `activationRegistry()` and `vault()` from the collection and
  `statics()` and `numeraire()` from the Fee Receiver;
- stores the Treasury and Operator Share;
- sets `maturityDelay = 6 hours` and the reentrancy status;
- registers the ERC-165 IDs for ERC-165, `IDiamondCut` and `IDiamondLoupe`;
- emits `RouterInitialized`.

It registers no Reward Asset. STATICS and the Numeraire are registered through the Asset Manager before the Genesis
Handoff.

### Interfaces

- `IGenesisExternal.sol`: the slices of the deployed Fee Receiver (`statics`, `numeraire`, `activeDistributor`,
  `harvest`, `acceptDistributor`, `distributorClaimable`, `claimDistributorFees`) and Activation Registry
  (`acceptConsumer`) that the router calls, and the recovery-distributor interface the vault and Fee Receiver call.
- `IGenesisRoles.sol`: the `GenesisFacet` surface, included in `IOperatorFeeRouterDiamond`.

### Libraries (`src/diamond/libraries/`)

- **`LibDiamond`:** selector storage, cut logic, the `cutsDisabled` latch and authority/pending authority.
- **`LibRouterStorage`:** the ERC-7201 layout accessor.
- **`LibGuard`:**
  - `nonReentrant` enter/exit on shared storage;
  - `enforceAuthority`;
  - `enforceAssetManager`, which is authority, or `try IAccessControl(authority).hasRole(PROPOSER_ROLE, msg.sender)`
    when authority has code.
- **`LibRewards`:**
  - `settle(id, asset, weight)`, with V1 semantics;
  - `settleAll(id, weight)`;
  - `distribute(book, amount, remainderRay)`, which merges the Held Forfeiture, normalizes the remainder, and then
    either holds the amount (Total Weight 0) or calls `LibIndexMath.indexDelta`;
  - `credit(asset, book, amount)`: the liability cap, `distribute`, then `totalAdded` and `liability`;
  - `settlementDelta`, a V1 copy.
- **`LibRegistration`:**
  - `transferState(id) → (nonce, lastTransferAt)` from the router's own record;
  - `trackingActive() → (active, startedAt)`;
  - `eligibleAt`, `status(id) → (RegistrationStatus, uint16 liveMultiplier)`;
  - `register`, `upgrade`, `forfeit`.
- **`LibGenesisFees`:** `collect()`, the harvest, claim and split in Req 20.3–20.6.
- **`LibExactTransfer`:** `pullExact` and `pushExact` with V1 balance-delta checks. `addRewards` updates the index and
  liability before it pulls, so a token callback during the pull never sees the deposit as surplus.

**Validity predicate** (Req 7.1):

```text
status(id):
  reg = registrations[id]; if reg.weight == 0 → None
  if collection.ownerOf(id) != reg.owner → Stale
  if transfers[id].nonce != reg.nonce → Stale
  m = registry.multiplierBps(id); require 10_000 ≤ m ≤ 12_500
  if m < reg.weight → Stale
  → Valid(m)
```

**Transfer callback** (Req 18):

```text
onGenesisTransition(id, previousOwner, nextOwner, _, _):
  require msg.sender == activationRegistry
  if previousOwner == nextOwner: return
  transfers[id].nonce += 1; transfers[id].lastTransferAt = now
```

**Forfeiture** (Req 8):

```text
forfeit(id, reg):
  totalWeight -= reg.weight
  for asset in rewardAssets:
    (amt, rem) = accrued + settlement at reg.weight, computed in memory; zero stored accrued/remainder
    if amt|rem: distribute(book, amt, rem)
    checkpointRay = book.indexRay      // after redistribution: id never shares in its own forfeit
  delete registrations[id]
```

**Registration** (Req 6):

```text
register(id):
  require trackingStart != 0 && registry.activeConsumer() == router
  (nonce, lastAt) = transfers[id]
  owner = ownerOf(id); require msg.sender == owner && owner != vault
  require now ≥ max(lastAt, trackingStart) + maturityDelay
  if registrations[id].weight != 0: require status == Stale; forfeit(id)
  m = multiplierBps(id) (bounded)
  collect()                            // once per call, before any Weight is added
  registrations[id] = (owner, nonce, m); totalWeight += m
  for asset in rewardAssets: checkpointRay = indexRay   // accrued/remainder already zero
```

**Fee collection** (Req 20):

```text
collect():
  if feeReceiver.activeDistributor() == router: try feeReceiver.harvest() {} catch {}
  for asset in (STATICS, numeraire):
    amount = feeReceiver.distributorClaimable(router, asset); if amount == 0: continue
    require claimDistributorFees(asset, router) reports and delivers exactly amount
    operator = registered(asset) && depositsEnabled(asset) && totalWeight != 0 ? amount * share / 10_000 : 0
    if operator != 0: credit(asset, operator)
    if amount - operator != 0: pushExact(asset, treasury, amount - operator)
```

**Credit recovery** (Req 21):

```text
accrueGenesisRecovery(amount):        // vault only; the vault has already sent the STATICS
  require amount != 0 && balance(STATICS) - liability(STATICS) ≥ amount
  if registered(STATICS) && depositsEnabled(STATICS): credit(STATICS, amount)   // held while Total Weight is zero
  else: pushExact(STATICS, treasury, amount)

acceptPendingGenesisRecovery(amount):  // the outgoing distributor, inside the Fee Receiver's handoff to this router
  require msg.sender == feeReceiver.activeDistributor() && feeReceiver.pendingDistributor() == router
  book it as accrueGenesisRecovery does

migratePendingGenesisRecovery(successor):    // fee receiver only
  if totalWeight != 0: release held(STATICS) into the index; return 0   // it belongs to registered Operators
  amount = held(STATICS); if amount == 0: return 0
  held = 0; liability -= amount; totalClaimed += amount
  pushExact(STATICS, successor, amount); successor.acceptPendingGenesisRecovery(amount)
```

`checkpointGenesisRecovery` changes nothing: the vault's transfer that follows it bumps the borrower's nonce, and the
borrower's registration is forfeited when next touched (Req 8.7).

### Events

```solidity
event RouterInitialized(address collection, address registry, address vault, address feeReceiver, address treasury, uint16 genesisRewardShareBps, uint64 maturityDelay);
event RouterFinalized();
event AuthorityTransferNominated(address indexed authority, address indexed nominee);
event AuthorityTransferCancelled(address indexed authority, address indexed nominee);
event AuthorityTransferred(address indexed previous, address indexed current);
event AuthorityRenounced(address indexed previous);
event MaturityDelayUpdated(uint64 previous, uint64 current);
event RewardAssetRegistered(address indexed asset);
event RewardAssetEnabled(address indexed asset, bool enabled);
event RewardAssetDeregistered(address indexed asset, uint256 expiredAmount);
event SurplusRecovered(address indexed asset, address indexed receiver, uint256 amount);
event RewardsAdded(address indexed contributor, address indexed asset, uint256 amount, uint256 totalWeight, uint256 indexRay);
event GenesisConsumerAccepted(uint64 trackingStartedAt);
event GenesisTransferObserved(uint256 indexed id, uint64 nonce, uint64 transferredAt);
event GenesisDistributorAccepted();
event GenesisFeesHarvested(address indexed asset, uint256 amount, uint256 operatorAmount, uint256 treasuryAmount);
event GenesisRecoveryAccrued(address indexed from, uint256 amount, uint256 operatorAmount, uint256 treasuryAmount);
event PendingGenesisRecoveryMigrated(address indexed successor, uint256 amount);
event GenesisRewardShareUpdated(uint16 previousShareBps, uint16 newShareBps);
event GenesisTreasuryUpdated(address indexed previousTreasury, address indexed newTreasury);
event OperatorRegistered(uint256 indexed id, address indexed owner, uint64 nonce, uint16 weight, uint256 totalWeight);
event OperatorWeightChanged(uint256 indexed id, uint16 previousWeight, uint16 currentWeight, uint256 totalWeight);
event OperatorRegistrationForfeited(uint256 indexed id, address indexed owner, uint64 nonce, uint16 weight, uint256 totalWeight);
event OperatorRewardsSettled(uint256 indexed id, address indexed asset, uint256 newlyAccrued, uint256 totalAccrued, uint256 remainderRay);
event OperatorRewardsForfeited(uint256 indexed id, address indexed asset, uint256 amount, uint256 remainderRay);
event ForfeitureRedistributed(address indexed asset, uint256 amount, uint256 remainderRay, uint256 denominator, uint256 indexRay);
event ForfeitureHeld(address indexed asset, uint256 amount, uint256 remainderRay, uint256 heldAmount, uint256 heldRemainderRay);
event OperatorRewardsClaimed(uint256 indexed id, address indexed owner, address indexed asset, address receiver, uint256 amount);
// plus EIP-2535 DiamondCut
```

`OperatorRewardsSettled` is emitted only when `newlyAccrued > 0`. This keeps 64-asset settlements from producing 64
empty logs.

## Data Models

```solidity
/// @custom:storage-location erc7201:equalfi.operatorFeeRouter.diamond
struct DiamondStorage {
    mapping(bytes4 => SelectorData) selectorData;
    mapping(address => FacetData) facetData;
    address[] facetAddresses;
    mapping(bytes4 => bool) supportedInterfaces;
    address authority;
    address pendingAuthority;
    bool cutsDisabled;
}

/// @custom:storage-location erc7201:equalfi.operatorFeeRouter.router
struct RouterStorage {
    address operatorCollection;
    address activationRegistry;
    address operatorVault;
    address feeReceiver;
    uint64 maturityDelay;
    bool initialized;
    uint256 reentrancyStatus;                 // 1 = not entered, 2 = entered
    uint256 totalWeight;
    address[] rewardAssets;                   // ≤ 64, unordered (swap-and-pop)
    mapping(address => RewardBook) books;
    mapping(address => bool) deregistered;
    mapping(address => uint256) expired;
    mapping(uint256 => Registration) registrations;
    mapping(uint256 => mapping(address => OperatorAssetState)) operatorAssets;
    address treasury;
    uint16 genesisRewardShareBps;
    uint64 trackingStartedAt;
    address statics;
    address numeraire;
    mapping(uint256 => TransferState) transfers;
    // append-only below this line
}

struct Registration { address owner; uint64 nonce; uint16 weight; }   // one slot; weight == 0 ⇔ none
struct TransferState { uint64 nonce; uint64 lastTransferAt; }          // one slot, written by the callback

struct RewardBook {
    uint256 indexRay;
    uint256 indexRemainder;
    uint256 totalAdded;
    uint256 totalClaimed;
    uint256 liability;
    uint128 heldForfeiture;                   // <= liability <= 2^96 - 1
    uint128 heldForfeitureRemainderRay;       // < RAY
    bool registered;
    bool depositsEnabled;
}

struct OperatorAssetState {
    uint256 checkpointRay;
    uint128 settlementRemainderRay;           // < RAY
    uint128 accrued;                          // <= liability <= 2^96 - 1
}
```

The router is not deployed yet, so `feeReceiver` takes the slot that held the Statics Diamond address in earlier
revisions of this design, and the Genesis fields follow the original layout.

V1's informational `totalForfeited` counters are not carried over: they feed no invariant, forfeiture events carry the
same amounts, and they cost two storage writes per asset on every forfeiture. Forfeiture settles in memory and writes
only zeros and the new checkpoint.

Slots are computed with `keccak256(abi.encode(uint256(keccak256(id)) - 1)) & ~bytes32(uint256(0xff))`. A
storage-layout test pins both slots and field offsets.

## Correctness Properties

| # | Property | Statement | Validates |
|---|---|---|---|
| 1 | Solvency | For every registered asset, `balanceOf(router) ≥ liability`. | 11.1, 11.2, 21.3 |
| 2 | Conservation | For every asset, `totalAdded = totalClaimed + liability + expired`, where `totalAdded` counts deposits and indexed Genesis credits and `totalClaimed` counts claims and migrated recovery. Liability is zero after deregistration. | 4.6, 11.4, 21.6 |
| 3 | No over-credit | For every registered asset, the sum over all Operators of settled plus unsettled entitlement, plus the Held Forfeiture, is at most the liability. | 11.3 |
| 4 | Weight sum | `totalWeight` equals the sum of `registrations[id].weight` over all IDs. | 6.7, 7.5, 8.1, 9.1 |
| 5 | Stale never paid | No claim transfers tokens for an ID whose stored owner ≠ `ownerOf`, whose stored nonce ≠ the recorded nonce, or whose Weight is above the live multiplier. | 7.1, 10.1, 10.2 |
| 6 | Registration gate | A Registration exists only if, at creation, the caller was `ownerOf`, the owner was not the vault, the router held the Consumer Role and maturity had elapsed. | 6.1–6.4, 14.1 |
| 7 | Forfeit neutrality | Processing a stale registration leaves liability unchanged. The forfeited ID's entitlement after processing is zero, and it receives none of its own forfeiture. | 8.1, 8.4, 8.5 |
| 8 | Finalization permanence | Once `cutsDisabled` is set, every `diamondCut` reverts, as does any other facet's call into the shared cut logic, and the selector mapping and facet set never change again through that logic. | 2.2, 2.3, 2.8 |
| 9 | Finalization neutrality | `finalize()` writes only `cutsDisabled`. | 2.5 |
| 10 | Single initialization | `initialize` succeeds at most once, and no function changes the dependency addresses. | 3.4, 3.5 |
| 11 | Asset bounds | `rewardAssets.length ≤ 64`, and a deregistered address never becomes registered again. | 4.2, 4.3 |
| 12 | Index monotonicity | `indexRay` never decreases. | 5.6, 8.2 |
| 13 | Weight monotonicity | A registration's Weight never decreases while it exists. | 9.3 |
| 14 | Deposit locality | `addRewards` writes only the asset's book. | 5.7 |
| 15 | Degraded liveness | When the router does not hold the Consumer Role, claims by valid registrations succeed and registrations revert. | 14.1, 14.2 |
| 16 | Zero-weight hold | When `totalWeight == 0`, forfeitures and recoveries add to the Held Forfeiture and the index does not move. The next distribution with nonzero weight, or a distributor handoff while weight is nonzero, drains the whole Held Forfeiture. | 8.3, 8.6, 21.4, 21.6 |
| 17 | Batch isolation | Forfeitures triggered by a batch registration accrue only to Registrations that existed before the batch. | 6.9 |
| 18 | Inspectable Diamond | No cut routes a selector to the Diamond itself, and no cut removes a loupe or ERC-165 selector, `diamondCut` or `finalize`. | 1.6, 1.7 |
| 19 | Transfer record | `onGenesisTransition` succeeds only for the registry, increments the nonce exactly when the owners differ, never decreases it, and writes nothing else. | 18.1–18.4 |
| 20 | Exact fee split | A collection indexes at most the Operator Share of what it claims and sends exactly the rest to the Treasury; the router keeps nothing unaccounted. | 20.4, 20.5 |
| 21 | Fees before Weight | No Registration created or upgraded in a call shares in fees attributed to the router before that call. | 6.10, 9.4 |
| 22 | Recovery backing | A recovery is credited only when the router already holds it above liability, and pending recovery only inside a handoff to the router; migration removes from liability exactly what it transfers. | 21.3, 21.5, 21.6 |

## Error Handling

**Custom errors:**

- access: `Unauthorized`, `NotPendingAuthority`, `NoPendingAuthority`, `NotFinalized`, `AlreadyFinalized`,
  `CutsDisabled`;
- initialization: `AlreadyInitialized`, `ZeroAddress`, `InvalidRewardShare`;
- Diamond: `FunctionNotFound`, `NativeAssetUnsupported`, `DiamondCannotBeFacet`, `SelectorRequired`;
- reward assets: `AddressHasNoCode`, `RewardAssetAlreadyRegistered`, `RewardAssetNotRegistered`,
  `RewardAssetDisabled`, `RewardAssetPermanentlyDeregistered`, `RewardAssetNotClaimOnly`, `RewardAssetLimitReached`,
  `UnsupportedRewardAssetDecimals`;
- deposits: `ZeroAmount`, `ZeroEffectiveWeight`, `RewardLiabilityLimitExceeded`, `NoHeldForfeiture`;
- transfers and surplus: `InvalidReceiver`, `InexactTokenTransfer`, `InsufficientSurplus`;
- recovery: `UnexpectedRecoveryFunds`;
- registration: `NotOperatorOwner`, `VaultCannotRegister`, `TransferTrackingUnavailable`,
  `OperatorNotMature(id, eligibleAt)`, `AlreadyRegistered`, `NotRegistered`, `InvalidMultiplier`;
- general: `NoRewards`, `InvalidBatchSize`, `InvalidMaturityDelay`, `Reentrancy`.

**Failure modes:**

- **A faulty cut breaks the transfer callback.** The registry calls the router directly, with no gas cap or try/catch,
  so a callback that reverts makes every Operator transfer revert, including the vault's recovery. The callback makes
  no external call, so only a cut can break it. Every cut is rehearsed on a fork with an Operator transfer before it
  executes (Req 19.8), inside the timelock's 24-hour window. If a broken cut executed anyway, the Genesis Owner could
  move the Consumer Role to a stand-in contract to unblock transfers, then back once a fixed cut lands.
- **The Genesis Owner moves the Consumer Role away.** Nonces stop advancing and new registrations stop. Existing
  registrations stay valid while the owner and multiplier match, and claims and syncs continue. A sell-and-buy-back
  during that time is caught only by the multiplier check, because a transfer resets activation to the base multiplier
  of 10,000; a round trip of a registration whose stored Weight is 10,000 goes undetected. `transferTrackingAvailable()`
  reports false throughout. If the role comes back, Tracking Start moves to that time and every Operator matures again
  (Req 14.4), because transfers during the gap were never recorded.
- **The Genesis Owner moves the Distributor Role away.** The Fee Receiver harvests to the router a last time and
  migrates the router's held STATICS to the successor. The router's next collection claims that last attribution;
  after it, collection finds nothing and costs only the views. The Fee Receiver activates each distributor once, so
  the router cannot take the role back (Req 22.4).
- **The pool harvest fails.** `collect()` skips it and still settles fees already attributed, so registrations and
  upgrades continue. The Fee Receiver's views and claim are not wrapped: if they reverted, registrations and upgrades
  would revert until it recovered. Claims would not be affected unless they raised a Weight.
- **Total Weight is zero.** Deposits revert (Req 5.3). Bonanza's and Rooms' readiness checks both require nonzero
  weight, so new rounds can't open until someone registers. Genesis Fees go to the Treasury in full, including for the
  6 hours after the Genesis Handoff in which no Operator is mature yet. Credit Recoveries and pending recovery migrated
  in at the handoff are held, and go to the Registrations that exist at the next STATICS distribution. Registration
  itself does not release them. A distributor handoff away from the router migrates them to the successor only while
  no weight is registered; otherwise it releases them to the registered Operators. **Launch rule:** register at least
  one matured Operator before pointing either game at the router.
- **A starved harvest.** `collect()` wraps the harvest in try/catch, so a caller could try to run it out of gas while
  the rest of the call completes, letting new Weight join before waiting fees are attributed. The harvest receives 63/64
  of the remaining gas, so that needs a harvest costing more than about 63 times the rest of the call; at about 1.7M
  gas on the live pool it is not possible.
- **A Genesis book at the liability cap.** Indexing fees into an asset whose liability is at the `uint96` cap reverts,
  and so would registrations and upgrades, which collect first. STATICS's supply is 10^27 units and WETH's far lower,
  both well below the cap of about 7.9 × 10^28.
- **A reward token's issuer burns or seizes the router's balance.** The asset becomes undercollateralized, and
  deposits are still accepted into it. Req 4.7 excludes such tokens; if one is registered anyway, governance disables
  its deposits.
- **A reward token reachable through a second address.** `recoverSurplus` on the second address sees the registered
  asset's backing as surplus. Req 4.7 excludes such tokens, and only the Authority can recover surplus.
- **A reward token stops honouring transfers.** Claims for that asset revert, while other assets are unaffected.
  Governance disables the token, then deregisters it, which expires its liability. Sync and forfeiture still iterate
  the asset but make no token calls.
- **Gas.** Registration, upgrade and forfeiture cost O(registered assets); deposits and claims do not. Measured with
  cold storage and a mock Fee Receiver with nothing to collect:

  | Operation | 1 asset | 4 assets | 64 assets |
  |---|---|---|---|
  | `registerOperator` | 141k | 222k | 1.83M |
  | `syncOperator` (upgrade) | 141k | 298k | 3.44M |
  | `syncOperator` (forfeit) | 104k | 241k | 2.98M |
  | `claimOperatorRewards` | 139k | 139k | 139k |
  | `addRewards` | 92k | 92k | 92k |

  On the live Genesis system (fork of chain 4663 at block 129,816,125), registration costs 1.80M with nothing to
  harvest and 2.45M with fees waiting, almost all of it the pool's `collectFees`; a weight upgrade pays the same
  harvest once per call. An Operator transfer costs 133k with the router as consumer, against 290k with the Launch
  Distributor. The five Genesis Handoff calls cost about 2.49M together.

  `MAX_OPERATOR_BATCH` is 32: a full batch fits comfortably at 4 assets (4.2M to register plus one harvest, 2.5M to
  forfeit). At the 64-asset cap a keeper sizes batches from the per-Operator cost (about 1.5M to register, 1.0M to
  forfeit within a batch); the worst single-Operator call, registering over a stale registration, is 1.8M plus the
  harvest.
- **Asset Manager lookup on a non-AccessControl authority.** `hasRole` is wrapped in try/catch and fails closed.
- **A facet outside the release build at Finalization.** Before Finalization the Authority can install any facet, and
  facet code can write the Diamond's storage directly, so the latch cannot stop such a facet from changing routing
  afterwards. The deployment tooling checks the live facets, selectors and code against the release build before
  `finalize()` executes (Req 19.7), within the timelock's 24-hour window. The loupe cannot show routing that an
  initializer wrote straight into storage, so every cut since deployment, including its initializer, is reviewed too.

## Testing Strategy

New tests go in `test/diamond/`. V1 tests stay as they are.

| File | Covers |
|---|---|
| `Fixture.sol`, `mocks/` | Mock collection, registry (consumer handoff, transfer and activation callbacks, tier reset on transfer) and Fee Receiver (distributor handoff with predecessor migration, harvest, claims). Tokens: standard, fee-on-transfer, rebasing, reentrant, false-returning, 19 decimals. |
| `DiamondLifecycle.t.sol` | Constructor cut, loupe, ERC-165, authority cut-only, self-facet rejection, loupe, `diamondCut` and `finalize` removal rejection, finalize latch including a facet calling the cut library, renounce gating, authority handover. (1, 2) |
| `Initialization.t.sol` | Dependencies read from the collection and Fee Receiver, Treasury and share checks, re-init through a later cut. (3) |
| `RewardAssets.t.sol` | Cap of 64 with slot reuse, decimals, enable/disable, deregistration expiry, surplus recovery, proposer path, fail-closed. (4, 12) |
| `Deposits.t.sol` | Exact transfer, zero weight, `uint96` cap, index remainder carry, Held Forfeiture merge, deposit locality, surplus seen by a token callback. (5, 8.3, 8.6) |
| `Registration.t.sol` | Owner-only (approved operator rejected), vault, maturity boundaries using `lastTransferAt` and Tracking Start, delay changes, batch limit, stale re-registration, batch forfeiture ordering and repeated IDs. (6, 13) |
| `Validity.t.sol` | Sale, round trip (nonce), `recoverToVault`, tier upgrade, multiplier drop, keeper batch sync. (7, 8, 9) |
| `Claims.t.sol` | Single and batch claims, stale returns zero, receiver rules, `NoRewards`, aggregated transfers. (10) |
| `DegradedTracking.t.sol` | Consumer moved away: registration stops, claims continue, round-trip detection limits, maturity restart on re-acceptance. (14) |
| `GenesisRoles.t.sol` | Consumer and distributor handoffs, callback recording and caller check, callback during an open router call, fee split, zero weight, unregistered and claim-only assets, inexact fee claims, newcomer and upgrade not sharing earlier fees, one harvest per batch, failing harvest, share changes splitting earlier fees at the old share, share and treasury configuration after finalize, recovery indexing, holding, backing and caller checks, pending recovery only inside a handoff, migration in and out, a handoff while Operators are registered, defaulted borrower forfeiture. (6.10, 8.7, 9.4, 18, 20, 21) |
| `Compatibility.t.sol` | Bonanza and Rooms `IOperatorFeeRouter` calls against the Diamond, including the zero-weight readiness gate. (15) |
| `Safety.t.sol` | Cross-facet reentrancy through a token hook, CEI ordering, inexact in and out. (17) |
| `StorageLayout.t.sol` | ERC-7201 slot constants and field offsets, including the Genesis fields and transfer records. (1.2) |
| `Gas.t.sol` | Register, sync-forfeit, upgrade and claim at 1, 4 and 64 assets. Sets `MAX_OPERATOR_BATCH`. |
| `invariant/RouterInvariant.t.sol` | A handler drives register, transfer, round trip, activation, deposit, Genesis fee collection, credit recovery, sync, claim, deregister and recover. Asserts Properties 1–5, 11–13, 16 and 20. |
| `fork/RouterGenesisHandoffFork.t.sol` | Env-gated fork of chain 4663 at a pinned block. Deploys through the real script and runs the Genesis Handoff against the deployed collection, registry, vault, Fee Receiver, Launch Distributor and canonical pool: sales, round trips and returns to the vault, activation upgrades, fee splits from real swaps, a real credit default and recovery, pending recovery migrating in under the live Fee Receiver's lock and out to a successor, a handoff away while an Operator is registered, transfer gas, and role-function caller checks. (18, 19.5, 20, 21, 22) |
| `Deployment.t.sol` + `scripts/check-metadata.sh` | The deploy script's selector set matches the facets, and it records the dependencies, Treasury and share. Every release artifact carries the CBOR/IPFS trailer. (19) |
| `test/test_diamond_manifest.py` | The finalizer's constructor and initializer encoding matches the ABI; it rejects a mismatched creation input, initializer, dependency, Treasury, share, facet record or runtime code, and a missing metadata hash, and it writes the final manifest before the Genesis Handoff. The pre-finalize check accepts the release build, including a reviewed facet copy and changed governance settings, and rejects an extra, missing, duplicated or altered facet, a dropped or misrouted selector, a different Diamond, a finalized router, changed dependencies and a missing Genesis role. (19.6, 19.7) |
| `scripts/diamond-rehearsal/` | The adversarial fork rehearsal and the upgrade check, described below. Its unit tests run in CI without a fork. (19.8, 23) |

### Adversarial fork rehearsal

The rehearsal deploys the release onto a Rehearsal Fork with the real deployment tooling, runs the Genesis Handoff,
and then attacks the router with mined transactions. It follows the Statics Phase 1 rehearsal's evidence model and
reuses the V1 rehearsal's write guards. Python orchestrates and `cast` sends every transaction.

| File | Role |
|---|---|
| `rehearse.py` | Command line (`run`, `upgrade`, `stop`) and runtime: upstream preflight, source export and build, the detached fork supervisor, write guards, evidence recording, timelock and Genesis Owner helpers, and the invariant audit. |
| `scenarios.py` | The scenario phases, in order. |
| `upgrade.py` | Reads a proposed cut, executes it through the timelock and runs the post-cut check. Shared by the `upgrade` command and the upgrade scenario. |
| `verify.py` | Checks a run's retained evidence offline. |
| `test_*.py` | Unit tests for the guards, the cut reader and the offline checker. |
| `test/rehearsal/DiamondRehearsal.sol` | Read-only probe, and fixtures that never touch the release: a stand-in consumer, a successor distributor, an extra facet and a facet whose transfer callback reverts. The V1 rehearsal's hostile tokens are reused. |

**Run.**

```mermaid
flowchart TD
    A[Upstream preflight: chain ID, anchor block and hash, code at every binding, executable state] --> B
    B[Export tracked source into the run directory, build, metadata check] --> C
    C[Start owned Anvil fork, set ownership marker, create actors] --> D
    D[Deploy with the release script; finalizer writes the final record; tampered candidate rejected] --> E
    E[Before the handoff: everything that needs a role fails] --> F
    F[Genesis Handoff, five calls; register STATICS and WETH; pre-finalize check passes] --> G
    G[Main line: registration, transfers, pool fees, credit default, hostile tokens, seeded sequence] --> H
    H[Isolated from a snapshot: capacity, consumer away, distributor away, cuts and upgrade check, authority and finalize] --> I
    I[Selector coverage, summary, offline verification]
```

- **Source.** The run copies the working tree's tracked files into its own directory, links the submodules, and builds
  and deploys from there. The deployment script's candidate, the finalizer's record and Forge's broadcast logs land in
  that copy, never in the repository. The run records the commit, the dirty state and a hash of the exported tree; a
  run from uncommitted source is diagnostic.
- **Writes.** Every write first checks the endpoint, Anvil's identity, chain ID 4663, the anchor block's hash and the
  run's ownership marker (Req 23.1). The deployment script and the finalizer get the fork's endpoint only; the
  upstream endpoint is removed from their environment.
- **Senders.** Actors are fresh addresses derived from a per-run secret, checked to have no code at the anchor. The
  Genesis Safe is impersonated for the Genesis Owner and timelock proposer roles. Operator owners are impersonated to
  sell, register and claim. Deployed Genesis contracts never send: a check that needs one as the caller, such as the
  vault trying to register, is a recorded `eth_call`. No deployed contract's code or storage is replaced, so value
  comes from real swaps on the canonical pool and a real credit default.
- **Governance.** Authority calls are scheduled on the deployed router timelock by the Safe, executed after the
  24-hour delay, and an early execution is mined to show it fails.
- **Isolation.** Scenarios that cannot be undone on chain (the distributor moving away, Finalization, renouncing
  authority, 64 assets) run from an Anvil snapshot, which is restored afterwards. Their transactions stay in the
  evidence, labeled with the branch they ran on.
- **Failures.** An expected failure is sent with a fixed gas limit so it is mined. Its receipt must have status 0, its
  root call must return the expected error selector, and a snapshot of the books, balances and Total Weight taken
  before must equal one taken after (Req 23.4).
- **Audit.** After each successful state change the probe scans all 5,555 Operators in a few calls and the runner
  checks Req 23.6 for every registered asset. Fee collections are checked against the Treasury's and the router's
  deltas.
- **Coverage.** Every selector the loupe reports is joined to successful transactions, committed nested calls and
  recorded reads. A call under a reverted frame does not count (Req 23.8).
- **Evidence.** Each transaction's receipt, transaction and call trace, every check, read and Anvil control call, the
  deployment records, gas observations and the summary go to an owner-only directory under the ignored
  `.rehearsal-results/`. `verify.py` checks it offline (Req 23.9).

**Upgrade check (Req 19.8, 23.10).** `rehearse.py upgrade CUT_JSON` reads a proposed cut:

```json
{
  "cuts": [{"artifact": "OperatorFacet", "action": "replace", "selectors": "artifact"}],
  "init": null,
  "calldata": "0x"
}
```

A facet is named by `artifact` (deployed on the fork from the build) or `address` (already on chain). `selectors` is a
list or `"artifact"` for all of the artifact's selectors. Without `--manifest`, the check first deploys and hands off
a fresh router, as for the full run; with it, the check uses the Diamond in that final record. It then schedules the
cut on the timelock, executes it after the delay and runs the post-cut check:

1. an Operator owner transfers an Operator to a fresh account;
2. after the Maturity Delay, the new owner registers it;
3. a Contributor deposits WETH;
4. swaps on the canonical pool, then a fee collection;
5. the new owner claims a nonzero amount;
6. the invariant audit.

Each step must be mined with status 1. A cut whose step fails is reported as failing, with the failing step. The
upgrade scenario runs this check on a reviewed copy of a facet, where it passes, and on a cut that makes the transfer
callback revert, where it must fail at the first step.

**What the rehearsal does not prove.** It is finite evidence at one block. Impersonation does not check Safe
signatures, signing hardware, key custody or transaction ordering on the live chain. The Launch Distributor holds no
pending recovery at current blocks, and the rehearsal never writes a deployed contract's storage, so migrating pending
recovery into the router is covered only by the Foundry fork test, which seeds it. Foundry unit, fuzz, invariant and
formal results are separate evidence.

Formal verification:

- Port V1's Certora accounting, conservation and settlement-math specs to a single-contract harness over the new
  libraries, including `GenesisFacet`, so the solvency and conservation invariants cover fee collection, recovery and
  migration (Properties 1–3, 7, 12, 20, 22).
- Add bounded Halmos properties for the finalize latch, the cut guards, the validity predicate and registration
  gating.
- Commit only a results summary.

## External Changes (outside this repository)

- **Statics:** none. The deployed Genesis contracts are used as they are, and the transfer-tracking change once planned
  for the Statics Diamond is withdrawn.
- **Genesis Owner:** runs the Genesis Handoff (Req 22) after full-match verification and after STATICS and WETH are
  registered as Reward Assets.
- **Bonanza and Rooms:**
  - Repoint the router after full-match verification and after at least one Operator is registered.
  - Bonanza's BONANZA asset needs the router approved as a BONANZA consumer.
  - The Bonanza flush tip is tracked separately.
