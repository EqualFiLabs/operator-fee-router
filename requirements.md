# Requirements Document

## Introduction

The Operator Fee Router distributes ERC-20 revenue from contributors such as Bonanza and Rooms to registered Statics
Genesis Operators, in proportion to each Operator's activation multiplier.

The router is an EIP-2535 Diamond. It can be upgraded through governance until an irreversible `finalize()`
permanently disables upgrades.

Operators earn only after their current owner registers them, and only once the holding period since their last
transfer has passed. The router never runs inside an NFT transfer. When it next touches a registration, it checks it
against the owner and the transfer nonce recorded by the Statics Diamond. If the token has been transferred since
registration, it forfeits that registration's unclaimed rewards to the remaining registered Operators.

## Glossary

- **Router Diamond:** the EIP-2535 proxy, at one address, that holds all router state and reward tokens.
- **Statics Diamond:** the Statics protocol Diamond. It records Genesis transfer state through the Activation
  Registry's transfer callback.
- **Operator:** a Statics Genesis NFT, IDs 1–5,555.
- **Operator Collection:** the Statics Genesis ERC-721 contract.
- **Activation Registry:** the Genesis activation registry. It is the source of each Operator's `multiplierBps`.
- **Operator Vault:** the Statics Genesis vault. It holds unsold inventory and never earns.
- **Transfer Nonce:** a per-Operator counter that the Statics Diamond increments on every owner-changing transfer,
  including vault recovery.
- **Last Transfer Time:** the timestamp of an Operator's most recent owner-changing transfer, as recorded by the
  Statics Diamond.
- **Tracking Start:** the timestamp at which the Statics Diamond began recording transfers.
- **Maturity Delay:** the minimum time after the Last Transfer Time, or after Tracking Start for an Operator not
  transferred since, before the Operator can be registered.
- **Registration:** the router's record of an Operator's owner, Transfer Nonce and Weight at the time it was
  registered.
- **Valid Registration:** a Registration whose stored owner equals the current `ownerOf`, whose stored Transfer Nonce
  equals the current Transfer Nonce, and whose stored Weight does not exceed the current `multiplierBps`.
- **Stale Registration:** a Registration that is no longer valid.
- **Weight:** a registered Operator's `multiplierBps`, from 10,000 to 12,500.
- **Total Weight:** the sum of the Weights of all Registrations the router has not yet removed.
- **Reward Asset:** an ERC-20 registered for deposits and claims.
- **Reward Index:** a per-asset, RAY-scaled running total of rewards per unit of Weight.
- **Forfeiture:** removing a Stale Registration's unclaimed rewards and redistributing them.
- **Held Forfeiture:** forfeited rewards of one asset that are waiting for nonzero Total Weight.
- **Contributor:** any account that deposits revenue through `addRewards`.
- **Authority:** the governance account that controls Diamond cuts and configuration.
- **Asset Manager:** the Authority, or an account the Authority designates for fast reward-asset registration and
  enablement.
- **Finalization:** permanently disabling Diamond cuts.

## Requirements

### Requirement 1: Diamond Architecture

**User Story:** As protocol governance, I want the router built as an upgradeable Diamond, so that defects found
before Finalization can be fixed without redeploying or migrating balances.

#### Acceptance Criteria

1. THE Router Diamond SHALL implement EIP-2535: `diamondCut`, the loupe functions and ERC-165 support.
2. THE Router Diamond SHALL hold all router state in ERC-7201 namespaced storage, and SHALL keep existing layouts
   compatible across upgrades.
3. THE Router Diamond SHALL allow only the Authority to execute `diamondCut`.
4. WHEN a cut executes, THE Router Diamond SHALL emit the EIP-2535 `DiamondCut` event.
5. THE Router Diamond SHALL hand over Authority in two steps (nominate, then accept) and SHALL allow the current
   Authority to cancel a nomination.
6. IF a cut would route a selector to the Router Diamond's own address, THEN the cut SHALL revert.
7. IF a cut would remove a loupe or ERC-165 selector, `diamondCut` or `finalize()`, THEN the cut SHALL revert. Those
   selectors MAY be replaced.

### Requirement 2: Permanent Finalization

**User Story:** As an Operator holder, I want upgrades to be permanently disabled once the router is proven, so that
its rules cannot change afterwards.

#### Acceptance Criteria

1. THE Router Diamond SHALL expose `finalize()`, callable only by the Authority.
2. WHEN `finalize()` succeeds, THE Router Diamond SHALL permanently reject any later `diamondCut`.
3. IF `finalize()` is called after Finalization, THEN THE Router Diamond SHALL revert.
4. THE Router Diamond SHALL expose a view reporting whether Finalization has occurred, and SHALL emit an event when it
   does.
5. Finalization SHALL NOT change balances, Registrations, Reward Indexes, liabilities or the selector-to-facet
   mapping.
6. After Finalization, THE Router Diamond SHALL keep the configuration powers listed in Requirements 4, 12 and 13,
   unless the Authority renounces them explicitly.
7. THE Authority SHALL be able to renounce authority only after Finalization.
8. After Finalization, THE Router Diamond SHALL reject a selector change made through its shared cut logic by any
   facet, not only through `diamondCut`.
9. Before `finalize()` executes, the installed facets, their selectors and their runtime code SHALL be confirmed to
   match the release build (Requirement 19.7).

### Requirement 3: Initialization and External Dependencies

**User Story:** As a deployer, I want the external dependencies checked and fixed at initialization, so that the
router cannot be wired to inconsistent Statics contracts.

#### Acceptance Criteria

1. THE Router Diamond SHALL record the Operator Collection, Activation Registry, Operator Vault and Statics Diamond
   addresses once, at initialization.
2. IF any of those addresses has no code, THEN initialization SHALL revert.
3. IF the collection's `COLLECTION_SIZE` is not 5,555, THEN initialization SHALL revert.
4. IF the collection's `vault()` or `activationRegistry()` does not match the configured address, THEN initialization
   SHALL revert.
5. IF the registry's `genesisCollection()` does not match the configured collection, THEN initialization SHALL
   revert.
6. IF the Statics Diamond's `genesisCollection()` or `genesisRecoveryVault()` does not match the configured addresses,
   THEN initialization SHALL revert.
7. THE Router Diamond SHALL NOT expose any function that changes these addresses after initialization.
8. IF initialization is attempted a second time, THEN THE Router Diamond SHALL revert.

### Requirement 4: Reward Asset Management

**User Story:** As governance, I want to control which ERC-20s Operators can be paid in, so that only exact-transfer
tokens the protocol accepts carry liabilities.

#### Acceptance Criteria

1. THE Asset Manager SHALL be able to register an ERC-20 as a Reward Asset.
2. IF the asset has no code, returns `decimals()` above 18, is already registered or was ever deregistered, THEN
   registration SHALL revert.
3. THE Router Diamond SHALL allow at most 64 Reward Assets registered at once, counting assets that are claim-only.
4. THE Asset Manager SHALL be able to enable or disable deposits for a registered Reward Asset. Disabling deposits
   SHALL NOT affect existing claims.
5. THE Authority SHALL be able to deregister a Reward Asset only while its deposits are disabled.
6. WHEN a Reward Asset is deregistered, its remaining liability SHALL expire and become recoverable surplus, and its
   slot SHALL become free.
7. Before registering a Reward Asset, THE Asset Manager SHALL confirm that its issuer cannot reduce the router's
   balance without a transfer from the router, and that its balances cannot be moved through a second contract
   address. The Router Diamond cannot detect either property.

### Requirement 5: Reward Deposits

**User Story:** As a Contributor, I want to deposit revenue in one call, so that every Valid Registration's share is
credited immediately.

#### Acceptance Criteria

1. ANY account SHALL be able to call `addRewards(asset, amount)` for a registered Reward Asset with deposits enabled.
2. IF the asset is unregistered or disabled, or the amount is zero, THEN `addRewards` SHALL revert.
3. IF Total Weight is zero, THEN `addRewards` SHALL revert.
4. THE Router Diamond SHALL require the exact amount to leave the sender and arrive at the Router Diamond.
5. IF the deposit would take the asset's outstanding liability above `type(uint96).max`, THEN `addRewards` SHALL
   revert.
6. WHEN a deposit succeeds, THE Router Diamond SHALL raise the asset's Reward Index by the amount divided by Total
   Weight, carrying the remainder forward exactly.
7. THE Router Diamond SHALL NOT check or modify individual Registrations during a deposit.

### Requirement 6: Operator Registration

**User Story:** As an Operator owner, I want to register my Operator, so that it earns a share of future deposits.

#### Acceptance Criteria

1. ONLY the current `ownerOf` an Operator SHALL be able to register it. Token approvals SHALL NOT grant this right.
2. IF the owner is the Operator Vault, THEN registration SHALL revert.
3. IF Tracking Start is zero, or the Statics Diamond is not the Activation Registry's active consumer, THEN
   registration SHALL revert.
4. IF fewer than the Maturity Delay seconds have passed since the Operator's Last Transfer Time, or since Tracking
   Start when it has not been transferred since, THEN registration SHALL revert.
5. IF the Operator already has a Valid Registration, THEN registration SHALL revert.
6. IF the Operator has a Stale Registration, THEN THE Router Diamond SHALL process it under Requirement 8 before
   creating the new Registration.
7. WHEN registration succeeds, THE Router Diamond SHALL record the owner, the current Transfer Nonce and the current
   `multiplierBps` as Weight, add that Weight to Total Weight, and start the Operator at the current Reward Index for
   every Reward Asset.
8. THE Router Diamond SHALL support registering several Operators in one call, up to a maximum batch size set in the
   design.
9. WHEN a batch registration includes Stale Registrations, THE Router Diamond SHALL process all of them before
   creating any Registration in that batch, so no Registration created by the batch shares in those forfeitures.

### Requirement 7: Registration Validity

**User Story:** As an Operator holder, I want rewards to follow only the account that registered and still holds the
Operator, so that a sale or round trip cannot carry earnings to anyone else.

#### Acceptance Criteria

1. THE Router Diamond SHALL treat a Registration as valid only while its stored owner and stored Transfer Nonce match
   the live values and its stored Weight does not exceed the live `multiplierBps`.
2. Before any claim, sync or re-registration acts on a Registration, THE Router Diamond SHALL check whether it is
   valid.
3. ANY account SHALL be able to sync an Operator. A sync SHALL process a Stale Registration under Requirement 8 and
   SHALL otherwise apply Requirement 9.
4. THE Router Diamond SHALL support syncing several Operators in one call, up to a maximum batch size set in the
   design.
5. `totalEffectiveWeight()` SHALL report Total Weight, including Stale Registrations not yet processed.

### Requirement 8: Forfeiture

**User Story:** As a registered Operator holder, I want rewards abandoned through a transfer to be redistributed to
registered Operators, so that no value is lost or captured by the old or new owner.

#### Acceptance Criteria

1. WHEN THE Router Diamond processes a Stale Registration, it SHALL settle that Registration's rewards at its stored
   Weight up to the current Reward Indexes, forfeit them, remove its Weight from Total Weight and delete it.
2. THE Router Diamond SHALL redistribute forfeited rewards to the remaining Total Weight through the Reward Index.
3. IF no Weight remains, THEN THE Router Diamond SHALL keep the forfeited rewards as a Held Forfeiture per asset and
   add them to the Reward Index at the asset's next index increase.
4. THE Router Diamond SHALL NOT pay forfeited rewards to the Stale Registration's owner or to the Operator's current
   owner, except as part of a later redistribution to all registered Weight.
5. Forfeiture SHALL NOT change any Reward Asset's total liability.
6. ANY account SHALL be able to redistribute an asset's Held Forfeiture while Total Weight is nonzero.

### Requirement 9: Weight Changes Without Transfer

**User Story:** As an Operator owner who activates a higher tier, I want my Weight raised without re-registering, so
that activation takes effect on future deposits.

#### Acceptance Criteria

1. WHEN a sync finds a Valid Registration whose live `multiplierBps` is higher than its stored Weight, THE Router
   Diamond SHALL settle at the old Weight and then apply the new Weight from the current Reward Indexes.
2. IF a live `multiplierBps` falls outside 10,000–12,500, THEN THE Router Diamond SHALL revert the operation that read
   it.
3. THE Router Diamond SHALL NOT lower a Registration's Weight. A live `multiplierBps` below the stored Weight makes the
   Registration stale.

### Requirement 10: Claims

**User Story:** As a registered Operator owner, I want to claim my rewards per asset or in bulk, so that I can
withdraw them whenever I choose.

#### Acceptance Criteria

1. ONLY the stored owner of a Valid Registration who is also the current `ownerOf` SHALL be able to claim for that
   Operator.
2. IF the Registration is stale, THEN the claim call SHALL process it under Requirement 8 and SHALL pay nothing.
3. THE Router Diamond SHALL pay exactly the settled amount to a receiver that is neither the zero address nor the
   Router Diamond.
4. IF nothing is claimable, THEN a claim for a single asset SHALL revert.
5. THE Router Diamond SHALL support claiming several assets and several Operators in one call.
6. THE Router Diamond SHALL require exact balance changes on every outbound transfer.

### Requirement 11: Accounting and Solvency

**User Story:** As any participant, I want every reward unit accounted for, so that the router can always pay what it
owes.

#### Acceptance Criteria

1. THE Router Diamond SHALL track an outstanding liability per Reward Asset.
2. THE Router Diamond's balance of each Reward Asset SHALL always be at least its outstanding liability.
3. Rounding SHALL never credit more than was deposited. Index and settlement remainders SHALL be carried, not
   discarded.
4. FOR each Reward Asset, the following SHALL equal total deposits: amount claimed, plus amount claimable, plus Held
   Forfeitures, plus expired liability, plus unindexed remainder.

### Requirement 12: Surplus Recovery

**User Story:** As governance, I want to recover tokens that are not owed to anyone, so that stray transfers and
expired liabilities are not stuck.

#### Acceptance Criteria

1. THE Authority SHALL be able to recover any token balance that exceeds that token's outstanding liability.
2. IF a recovery request exceeds the available surplus, THEN it SHALL revert.
3. THE Router Diamond SHALL reject native ETH.

### Requirement 13: Maturity Delay Configuration

**User Story:** As governance, I want the Maturity Delay adjustable within fixed bounds, so that it can be tuned if
Operators are held briefly around large deposits.

#### Acceptance Criteria

1. THE Maturity Delay SHALL default to 6 hours.
2. THE Authority SHALL be able to set the Maturity Delay between 1 hour and 14 days. Values outside that range SHALL
   revert.
3. A change SHALL apply only to future registrations and SHALL NOT affect existing Valid Registrations.

### Requirement 14: Degraded Transfer Tracking

**User Story:** As a registered Operator holder, I want to keep claiming if the Statics Diamond's tracking becomes
unavailable, so that my rewards are never frozen by an external dependency.

#### Acceptance Criteria

1. IF the Statics Diamond is not the Activation Registry's active consumer, or its transfer-state view reverts, THEN
   new registrations SHALL revert.
2. IF the transfer-state view reverts or returns malformed data, THEN claims and syncs SHALL continue, judging
   validity by owner and `multiplierBps` alone. WHILE the view returns data, THE Router Diamond SHALL keep checking the
   Transfer Nonce.
3. THE Router Diamond SHALL expose a view reporting whether transfer tracking is currently available.

### Requirement 15: Contributor Compatibility

**User Story:** As a Bonanza or Rooms integrator, I want the router to keep the interface my contracts already use,
so that I can switch to it with a configuration change only.

#### Acceptance Criteria

1. THE Router Diamond SHALL expose `addRewards(address,uint256)`, `isRewardAsset(address)`,
   `rewardAssetEnabled(address)`, `bootstrapFinalized()` and `totalEffectiveWeight()`, with V1 signatures.
2. `bootstrapFinalized()` SHALL return true once the Router Diamond is initialized.
3. THE Router Diamond SHALL keep `claimOperatorRewards(uint256,address,address)` and
   `pendingOperatorRewards(uint256,address)` with V1 signatures.

### Requirement 16: Observability

**User Story:** As an indexer or interface, I want complete events and views, so that Registrations, rewards and
eligibility can be reconstructed and shown.

#### Acceptance Criteria

1. THE Router Diamond SHALL emit events for:
   - Reward Asset registration, enablement and deregistration;
   - deposits and Reward Index changes;
   - registration and Weight changes;
   - Forfeiture, Held Forfeiture and redistribution;
   - claims and surplus recovery;
   - Maturity Delay changes, Authority transfers and Finalization.
2. THE Router Diamond SHALL expose, per Operator: its Registration, whether it is valid, its earliest registration
   time and its pending rewards per asset.
3. Pending rewards for a Stale Registration SHALL be reported as zero.

### Requirement 17: Safety

**User Story:** As any participant, I want value-moving calls protected against reentrancy and inexact tokens, so
that a malicious token or receiver cannot corrupt accounting.

#### Acceptance Criteria

1. THE Router Diamond SHALL apply one Diamond-wide reentrancy guard to every function that moves value or changes
   Registrations.
2. THE Router Diamond SHALL update state before external token transfers.
3. THE Router Diamond SHALL support only exact-transfer, non-rebasing ERC-20 Reward Assets, and SHALL revert on any
   inexact transfer.

### Requirement 18: Statics Transfer-Source Interface

**User Story:** As the router, I need a minimal, stable transfer record from the Statics Diamond, so that I can detect
transfers without being called during them.

#### Acceptance Criteria

1. THE Router Diamond SHALL depend only on these Statics Diamond views:
   - `genesisTransferState(uint256) → (uint64 nonce, uint64 lastTransferAt)`;
   - `genesisTransferTrackingStartedAt() → uint64`;
   - `genesisCollection()`;
   - `genesisRecoveryVault()`.
2. THE Statics Diamond SHALL increment the Transfer Nonce and set Last Transfer Time on every owner-changing transfer,
   including `recoverToVault`, and SHALL never decrease a Transfer Nonce.
3. THE Statics Diamond SHALL NOT call the router during a Genesis transfer.

### Requirement 19: Deployment and Verification

**User Story:** As the deployer, I want every facet deployed reproducibly and verified, so that the deployed code can
be proven to match the source.

#### Acceptance Criteria

1. Every deployed facet, initializer and the Diamond itself SHALL be compiled with `bytecode_hash = "ipfs"` and
   `cbor_metadata = true`.
2. Every deployed artifact SHALL be checked for its embedded metadata hash before broadcast.
3. THE deployment SHALL retain the compiler version, Standard JSON input and settings, and SHALL record each facet's
   address, runtime code hash and selector set in a deployment record.
4. THE Router Diamond SHALL NOT have a Reward Asset registered or a Contributor pointed at it until every deployed
   contract has full-match explorer verification.
5. THE deployment SHALL target Robinhood Chain, chain ID 4663, and SHALL be rehearsed on a mainnet fork first.
6. THE final deployment record SHALL be written only after the Diamond's creation transaction input and every
   deployed contract's runtime code match the metadata-checked release build, and transfer tracking is available.
7. THE deployment tooling SHALL provide a read-only check, run before `finalize()` executes, that passes only when the
   Router Diamond is unfinalized, every installed facet's runtime code equals a distinct release facet, every release
   facet is installed, the loupe routes exactly each facet's release selectors to it, the dependencies match the final
   deployment record and transfer tracking is available.

## Non-Goals

- Migrating V1 state. V1 holds no balances.
- Bootstrapping or automatically enrolling Operators.
- Any callback into the router during a Genesis transfer.
- Streaming deposits over time.
- Crediting the previous owner on transfer. Unclaimed rewards are forfeited, so owners claim before selling.
- A global pause.
