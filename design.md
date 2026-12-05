# Design Document: Operator Fee Router Diamond

## Overview

The Operator Fee Router Diamond keeps V1's per-asset RAY index accounting and puts it behind an EIP-2535 Diamond that
can be finalized irreversibly. It replaces V1's automatic enrolment with owner registration that is checked lazily.

A registration stores the owner, the Statics Transfer Nonce and the Weight at the time of registration. Any later touch
(claim, sync or re-registration) compares that snapshot with live state. A mismatch forfeits the registration's
unclaimed rewards to the remaining registered Weight.

Nothing in the router runs during an NFT transfer. That is why the asset cap can stay at 64, and a broken router can
never block Statics transfers.

### Key Design Decisions

1. **Constructor-time cut, no deployer admin.** The Diamond constructor installs all facets and runs the initializer in
   the deployment transaction. Authority goes straight to the router timelock, so no account exists that could
   configure the Diamond outside the timelock (Req 1, 3).
2. **Finalization is a storage latch.** `finalize()` sets `cutsDisabled`. The shared cut logic,
   `LibDiamond.diamondCut`, checks the latch before any change, so neither `diamondCut` nor another facet calling that
   logic can cut afterwards, and no code path clears it. Facet code can still write the Diamond's storage directly, so
   the latch only freezes audited code if the installed facets are the release build; that is checked before
   `finalize()` executes (Req 2, 19.7).
3. **Authority is the existing router timelock.** Its 24-hour delay applies to cuts, finalization, deregistration,
   surplus recovery and Maturity Delay changes. Accounts holding `PROPOSER_ROLE` on that timelock act as Asset
   Managers, as in V1. If authority later moves to a non-AccessControl account, the role lookup fails closed (Req 4, 12,
   13).
4. **Lazy validity, no callback.** Validity is a pure function of the stored snapshot and three live reads: `ownerOf`,
   the Statics nonce and `multiplierBps`. Statics needs no knowledge of the router (Req 7, 18).
5. **The validity predicate fails safe.**
   - The owner and multiplier are always checked.
   - The nonce is checked whenever it can be read.
   - Registration needs the full tracking guarantee.
   - Claims don't depend on Statics remaining healthy (Req 7.1, 14).
6. **Stale Weight stays in Total Weight until processed.** Deposits never touch registrations. The stale share of each
   deposit is recovered and redistributed when the registration is processed (Req 5.7, 7.5, 8).
7. **One distribution path.** Deposits, forfeitures and held-forfeiture flushes all go through
   `LibRewards.distribute`, which also absorbs any Held Forfeiture. This gives one place for index math and one carry
   rule (Req 5.6, 8.2, 8.3, 8.6, 11.3).
8. **V1 math is reused unchanged:**
   - `LibIndexMath.indexDelta`;
   - the `mulDiv`/`mulmod` settlement delta;
   - exact-transfer balance checks;
   - the `uint96` liability cap;
   - the 64-asset cap and the decimals ≤ 18 limit.

   These already have V1 test and formal coverage (Req 4, 5, 11, 17).
9. **Facets split by role, logic in internal libraries.** Facets are thin entry points. Shared state transitions live in
   libraries, so a fix before Finalization replaces logic consistently and every facet stays under 24 KB.
10. **ERC-7201 namespaces, append-only.** There are two namespaces, Diamond and router. Upgrades before Finalization
    may only append fields (Req 1.2).
11. **V1 sources stay frozen.** New code lives under `src/diamond/`. V1 files stay byte-for-byte unchanged, apart from
    the shared, unmodified `LibIndexMath` import.
12. **Metadata is always embedded.** `foundry.toml` switches to `bytecode_hash = "ipfs"` and `cbor_metadata = true`. A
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
  end
  subgraph Statics
    NFT[Operator Collection<br/>ownerOf]
    REG[Activation Registry<br/>multiplierBps, activeConsumer]
    SD[Statics Diamond<br/>genesisTransferState<br/>genesisTransferTrackingStartedAt]
  end
  TL[Router Timelock 24h] -->|authority| GF & CF & AF
  B & R -->|addRewards| DF
  Holder -->|register / claim| OF
  Keeper -->|syncOperators| OF
  OF -. view reads .-> NFT & REG & SD
  NFT -->|transfer hook| REG -->|consumer callback| SD
```

The only arrows into the router come from contributors, holders, keepers and the timelock. Statics never calls the
router.

**Router lifecycle:**

```mermaid
stateDiagram-v2
  [*] --> Upgradeable: constructor (cuts + init)
  Upgradeable --> Upgradeable: diamondCut (authority, 24h)
  Upgradeable --> Finalized: finalize() (authority, 24h)
  Finalized --> Finalized: asset mgmt, surplus, maturity, authority handover
  Finalized --> Ownerless: renounceAuthority()
```

**Registration lifecycle for one Operator:**

```mermaid
stateDiagram-v2
  [*] --> None
  None --> Valid: registerOperator (owner, matured, not vault, tracking available)
  Valid --> Valid: sync with higher multiplier (Weight raised)
  Valid --> Stale: transfer / round trip / multiplier drop (detected lazily)
  Stale --> None: sync or claim (forfeit + delete)
  Stale --> Valid: registerOperator by new owner (forfeit, then register)
```

**Claim with lazy validation:**

```mermaid
sequenceDiagram
  participant H as Holder
  participant OF as OperatorFacet
  participant NFT as Collection
  participant SD as Statics Diamond
  participant REG as Registry
  H->>OF: claimOperatorRewards(id, asset, to)
  OF->>NFT: ownerOf(id)
  OF->>SD: genesisTransferState(id) [staticcall, tolerant]
  OF->>REG: multiplierBps(id)
  alt stale
    OF->>OF: forfeit all assets, delete registration
    OF-->>H: 0
  else valid
    OF->>OF: raise Weight if higher, settle asset
    OF->>H: exact transfer
  end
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
  - Checks every entry and processes each Stale Registration first, then creates all the Registrations.
  - Forfeitures the batch triggers go only to Registrations that existed before it.
  - A repeated ID reverts with `AlreadyRegistered`.
- **Single claim:**
  - A stale registration is processed and the call returns 0 without reverting.
  - On a valid registration, the caller must be the stored owner. A zero amount reverts with `NoRewards`.
- **Batch claim:**
  - Processes and skips stale entries.
  - Requires the caller to own every valid entry.
  - Totals each asset and makes one exact transfer per asset. It never reverts on zero.

### `RouterViewFacet` (Req 3, 7.5, 14.3, 16)

```solidity
enum RegistrationStatus { None, Valid, Stale }

function registrationOf(uint256 id) external view returns (address owner, uint64 nonce, uint16 weight);
function registrationStatus(uint256 id) external view returns (RegistrationStatus);
function effectiveWeight(uint256 id) external view returns (uint256);
function eligibleAt(uint256 id) external view returns (uint64);           // 0 while registration is closed
function pendingOperatorRewards(uint256 id, address asset) external view returns (uint256); // 0 unless Valid
function pendingOperatorRewardsAll(uint256 id) external view returns (address[] memory, uint256[] memory);
function transferTrackingAvailable() external view returns (bool);
function operatorCollection() external view returns (address);
function activationRegistry() external view returns (address);
function operatorVault() external view returns (address);
function staticsDiamond() external view returns (address);
// constants: RAY, COLLECTION_SIZE, MAX_REWARD_ASSETS (64), MAX_REWARD_ASSET_DECIMALS (18),
// MAX_OUTSTANDING_REWARD_UNITS (uint96 max), MIN/MAX_MULTIPLIER_BPS, MIN/MAX_MATURITY_DELAY, MAX_OPERATOR_BATCH (32)
```

### `src/diamond/init/OperatorFeeRouterInit.sol` (Req 3)

```solidity
struct InitParams { address operatorCollection; address activationRegistry; address operatorVault; address staticsDiamond; }
function initialize(InitParams calldata p) external; // delegatecalled once; reverts AlreadyInitialized
```

The initializer:

- runs all Req 3 checks;
- requires `statics.genesisRecoveryVault() == collection.vault()`;
- stores the four addresses;
- sets `maturityDelay = 6 hours` and the reentrancy status;
- registers the ERC-165 IDs for ERC-165, `IDiamondCut` and `IDiamondLoupe`;
- emits `RouterInitialized`.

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
  - `settlementDelta`, a V1 copy.
- **`LibRegistration`:**
  - `readTransferState(id) → (bool ok, uint64 nonce, uint64 lastTransferAt)`: a low-level `staticcall` that accepts
    exactly 64 bytes of return data;
  - `trackingAvailable()`;
  - `status(id) → (RegistrationStatus, uint16 liveMultiplier)`;
  - `register`, `upgrade`, `forfeit`.
- **`LibExactTransfer`:** `pullExact` and `pushExact` with V1 balance-delta checks. `addRewards` updates the index and
  liability before it pulls, so a token callback during the pull never sees the deposit as surplus.

**Validity predicate** (Req 7.1, 14.2):

```text
status(id):
  reg = registrations[id]; if reg.weight == 0 → None
  if collection.ownerOf(id) != reg.owner → Stale
  (ok, nonce, _) = readTransferState(id); if ok && nonce != reg.nonce → Stale
  m = registry.multiplierBps(id); require 10_000 ≤ m ≤ 12_500
  if m < reg.weight → Stale
  → Valid(m)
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
  (ok, nonce, lastAt) = readTransferState(id); require ok && trackingAvailable()
  owner = ownerOf(id); require msg.sender == owner && owner != vault
  require now ≥ (lastAt != 0 ? lastAt : trackingStart) + maturityDelay
  if registrations[id].weight != 0: require status == Stale; forfeit(id)
  m = multiplierBps(id) (bounded); registrations[id] = (owner, nonce, m); totalWeight += m
  for asset in rewardAssets: checkpointRay = indexRay   // accrued/remainder already zero
```

`trackingAvailable()` holds when:

- `trackingStart != 0`;
- `registry.activeConsumer() == staticsDiamond`;
- the transfer view returns well-formed data.

### Events

```solidity
event RouterInitialized(address collection, address registry, address vault, address staticsDiamond, uint64 maturityDelay);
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
    address staticsDiamond;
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
    // append-only below this line
}

struct Registration { address owner; uint64 nonce; uint16 weight; }   // one slot; weight == 0 ⇔ none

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

V1's informational `totalForfeited` counters are not carried over: they feed no invariant, forfeiture events carry the
same amounts, and they cost two storage writes per asset on every forfeiture. Forfeiture settles in memory and writes
only zeros and the new checkpoint.

Slots are computed with `keccak256(abi.encode(uint256(keccak256(id)) - 1)) & ~bytes32(uint256(0xff))`. A
storage-layout test pins both slots and field offsets.

## Correctness Properties

| # | Property | Statement | Validates |
|---|---|---|---|
| 1 | Solvency | For every registered asset, `balanceOf(router) ≥ liability`. | 11.1, 11.2 |
| 2 | Conservation | For every asset, `totalAdded = totalClaimed + liability + expired`. Liability is zero after deregistration. | 4.6, 11.4 |
| 3 | No over-credit | For every registered asset, the sum over all Operators of settled plus unsettled entitlement, plus the Held Forfeiture, is at most the liability. | 11.3 |
| 4 | Weight sum | `totalWeight` equals the sum of `registrations[id].weight` over all IDs. | 6.7, 7.5, 8.1, 9.1 |
| 5 | Stale never paid | No claim transfers tokens for an ID whose stored owner ≠ `ownerOf`, whose stored nonce ≠ a readable live nonce, or whose Weight is above the live multiplier. | 7.1, 10.1, 10.2 |
| 6 | Registration gate | A Registration exists only if, at creation, the caller was `ownerOf`, the owner was not the vault, tracking was available and maturity had elapsed. | 6.1–6.4, 14.1 |
| 7 | Forfeit neutrality | Processing a stale registration leaves liability unchanged. The forfeited ID's entitlement after processing is zero, and it receives none of its own forfeiture. | 8.1, 8.4, 8.5 |
| 8 | Finalization permanence | Once `cutsDisabled` is set, every `diamondCut` reverts, as does any other facet's call into the shared cut logic, and the selector mapping and facet set never change again through that logic. | 2.2, 2.3, 2.8 |
| 9 | Finalization neutrality | `finalize()` writes only `cutsDisabled`. | 2.5 |
| 10 | Single initialization | `initialize` succeeds at most once, and no function changes the dependency addresses. | 3.7, 3.8 |
| 11 | Asset bounds | `rewardAssets.length ≤ 64`, and a deregistered address never becomes registered again. | 4.2, 4.3 |
| 12 | Index monotonicity | `indexRay` never decreases. | 5.6, 8.2 |
| 13 | Weight monotonicity | A registration's Weight never decreases while it exists. | 9.3 |
| 14 | Deposit locality | `addRewards` writes only the asset's book. | 5.7 |
| 15 | Degraded liveness | When the transfer view reverts, claims by owner-valid registrations succeed and registrations revert. | 14.1, 14.2 |
| 16 | Zero-weight hold | When `totalWeight == 0`, forfeitures add to the Held Forfeiture and the index does not move. The next distribution with nonzero weight drains the whole Held Forfeiture. | 8.3, 8.6 |
| 17 | Batch isolation | Forfeitures triggered by a batch registration accrue only to Registrations that existed before the batch. | 6.9 |
| 18 | Inspectable Diamond | No cut routes a selector to the Diamond itself, and no cut removes a loupe or ERC-165 selector, `diamondCut` or `finalize`. | 1.6, 1.7 |

## Error Handling

**Custom errors:**

- access: `Unauthorized`, `NotPendingAuthority`, `NoPendingAuthority`, `NotFinalized`, `AlreadyFinalized`,
  `CutsDisabled`;
- initialization: `AlreadyInitialized`, `ZeroAddress`, `AddressHasNoCode`, `InvalidCollectionSize`,
  `InvalidCollectionVault`, `InvalidCollectionRegistry`, `InvalidRegistryCollection`, `InvalidStaticsCollection`,
  `InvalidStaticsVault`;
- Diamond: `FunctionNotFound`, `NativeAssetUnsupported`, `DiamondCannotBeFacet`, `SelectorRequired`;
- reward assets: `RewardAssetAlreadyRegistered`, `RewardAssetNotRegistered`, `RewardAssetDisabled`,
  `RewardAssetPermanentlyDeregistered`, `RewardAssetNotClaimOnly`, `RewardAssetLimitReached`,
  `UnsupportedRewardAssetDecimals`;
- deposits: `ZeroAmount`, `ZeroEffectiveWeight`, `RewardLiabilityLimitExceeded`, `NoHeldForfeiture`;
- transfers and surplus: `InvalidReceiver`, `InexactTokenTransfer`, `InsufficientSurplus`;
- registration: `NotOperatorOwner`, `VaultCannotRegister`, `TransferTrackingUnavailable`,
  `OperatorNotMature(id, eligibleAt)`, `AlreadyRegistered`, `NotRegistered`, `InvalidMultiplier`;
- general: `NoRewards`, `InvalidBatchSize`, `InvalidMaturityDelay`, `Reentrancy`.

**Failure modes:**

- **Statics view reverts or is removed.** New registrations stop. Claims and syncs continue on the owner and multiplier
  checks.
- **Statics stops being the registry's active consumer.** Nonces freeze: the view still answers, with the last nonce it
  recorded. Existing registrations stay valid while the owner and multiplier match, and new registrations stop.
  Pointing the router at a different Statics Diamond requires a cut before Finalization. After Finalization,
  registration would stay closed for good. **Operational rule:** finalize only once the Statics consumer arrangement
  is settled.
- **What either mode leaves undetected.** While the nonce is unreadable or frozen, only the multiplier check catches a
  sell-and-buy-back, because a transfer resets activation to the base multiplier of 10,000. A round trip of a
  registration whose stored Weight is 10,000 therefore goes undetected. That covers Operators never activated and
  Operators activated after registering but not synced or claimed since. Any sync or claim after an activation raises
  the stored Weight and closes the gap. Both modes need a Statics upgrade, consumer migration or Statics fault, and
  `transferTrackingAvailable()` reports false throughout, so it is the signal to monitor.
- **Statics nonce reset by a faulty Statics upgrade.** Every registration becomes stale. Value is preserved: processing
  moves it to the index and to the Held Forfeiture. Req 18.2 forbids such an upgrade.
- **Total Weight reaches zero.** Deposits revert (Req 5.3). Bonanza's and Rooms' readiness checks both require nonzero
  weight, so new rounds can't open until someone registers. **Launch rule:** register at least one matured Operator
  before pointing either game at the router.
- **A reward token's issuer burns or seizes the router's balance.** The asset becomes undercollateralized, and
  deposits are still accepted into it. Req 4.7 excludes such tokens; if one is registered anyway, governance disables
  its deposits.
- **A reward token reachable through a second address.** `recoverSurplus` on the second address sees the registered
  asset's backing as surplus. Req 4.7 excludes such tokens, and only the Authority can recover surplus.
- **A reward token stops honouring transfers.** Claims for that asset revert, while other assets are unaffected.
  Governance disables the token, then deregisters it, which expires its liability. Sync and forfeiture still iterate
  the asset but make no token calls.
- **Gas.** Registration, upgrade and forfeiture cost O(registered assets); deposits and claims do not. Measured with
  cold storage:

  | Operation | 1 asset | 4 assets | 64 assets |
  |---|---|---|---|
  | `registerOperator` | 130k | 211k | 1.82M |
  | `syncOperator` (upgrade) | 131k | 288k | 3.43M |
  | `syncOperator` (forfeit) | 104k | 241k | 2.98M |
  | `claimOperatorRewards` | 147k | 147k | 147k |
  | `addRewards` | 92k | 92k | 92k |

  `MAX_OPERATOR_BATCH` is 32: a full batch fits comfortably at 4 assets (4.3M to register, 2.5M to forfeit). At the
  64-asset cap a keeper sizes batches from the per-Operator cost (about 1.5M to register, 1.0M to forfeit within a
  batch); the worst single-Operator call, registering over a stale registration, is 1.8M. No transfer path is affected.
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
| `Fixture.sol`, `mocks/` | Mock collection, registry (with `activeConsumer`) and transfer source (settable nonce, revert, malformed return). Tokens: standard, fee-on-transfer, rebasing, reentrant, false-returning, 19 decimals. |
| `DiamondLifecycle.t.sol` | Constructor cut, loupe, ERC-165, authority cut-only, self-facet rejection, loupe, `diamondCut` and `finalize` removal rejection, finalize latch including a facet calling the cut library, renounce gating, authority handover. (1, 2) |
| `Initialization.t.sol` | Each Req 3 revert, re-init through a later cut. (3) |
| `RewardAssets.t.sol` | Cap of 64 with slot reuse, decimals, enable/disable, deregistration expiry, surplus recovery, proposer path, fail-closed. (4, 12) |
| `Deposits.t.sol` | Exact transfer, zero weight, `uint96` cap, index remainder carry, Held Forfeiture merge, deposit locality, surplus seen by a token callback. (5, 8.3, 8.6) |
| `Registration.t.sol` | Owner-only (approved operator rejected), vault, maturity boundaries using `lastTransferAt` and tracking start, delay changes, batch limit, stale re-registration, batch forfeiture ordering and repeated IDs. (6, 13) |
| `Validity.t.sol` | Sale, round trip (nonce), round trip with the view down (multiplier), `recoverToVault`, tier upgrade, multiplier drop, keeper batch sync. (7, 8, 9) |
| `Claims.t.sol` | Single and batch claims, stale returns zero, receiver rules, `NoRewards`, aggregated transfers. (10) |
| `DegradedTracking.t.sol` | Consumer switched, view reverts, malformed data, recovery. (14) |
| `Compatibility.t.sol` | Bonanza and Rooms `IOperatorFeeRouter` calls against the Diamond, including the zero-weight readiness gate. (15) |
| `Safety.t.sol` | Cross-facet reentrancy through a token hook, CEI ordering, inexact in and out. (17) |
| `StorageLayout.t.sol` | ERC-7201 slot constants and field offsets. (1.2) |
| `Gas.t.sol` | Register, sync-forfeit, upgrade and claim at 1, 4 and 64 assets. Sets `MAX_OPERATOR_BATCH`. |
| `invariant/RouterInvariant.t.sol` | A handler drives register, transfer, round trip, activation, deposit, sync, claim, deregister and recover. Asserts Properties 1–4, 7, 11–13 and 16. |
| `fork/RouterDiamondFork.t.sol` | Env-gated chain 4663 fork with the Statics transfer-tracking upgrade applied: real collection, registry, vault buy/redeem and `recoverToVault`. (7, 8, 18, 19.5) |
| `Deployment.t.sol` + `scripts/check-metadata.sh` | The deploy script's selector set matches the facets and it refuses a router without live tracking. Every release artifact carries the CBOR/IPFS trailer. (19) |
| `test/test_diamond_manifest.py` | The finalizer's constructor encoding matches the ABI; it rejects a mismatched creation input, initializer, dependency, facet record or runtime code, a missing metadata hash and unavailable tracking. The pre-finalize check accepts the release build, including a reviewed facet copy, and rejects an extra, missing, duplicated or altered facet, a dropped or misrouted selector, a different Diamond, a finalized router, changed dependencies and unavailable tracking. (19.6, 19.7) |

Formal verification:

- Port V1's Certora accounting, conservation and settlement-math specs to a single-contract harness over the new
  libraries (Properties 1–3, 7, 12).
- Add bounded Halmos properties for the finalize latch, the cut guards, the validity predicate and registration
  gating.
- Commit only a results summary.

## External Changes (outside this repository)

- **Statics #146:**
  - Remove the router callback, the acknowledgement check and `bindGenesisOperatorFeeRouter`.
  - Keep `genesisTransferState` and `genesisTransferTrackingStartedAt`.
  - Keep nonces monotonic.
- **Statics (separate change):** wipe Diamond Genesis registration on owner-changing transfers and recovery, and update
  the integration documentation.
- **Bonanza and Rooms:**
  - Repoint the router after full-match verification and after at least one Operator is registered.
  - Bonanza's BONANZA asset needs the router approved as a BONANZA consumer.
  - The Bonanza flush tip is tracked separately.
