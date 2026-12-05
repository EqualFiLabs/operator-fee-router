# Requirements Document

## Introduction

The Operator Fee Router distributes ERC-20 revenue to registered Statics Genesis Operators, in proportion to each
Operator's activation multiplier. The revenue comes from contributors such as Bonanza and Rooms, from the Operator share
of the canonical STATICS pool's fees, and from STATICS that the Genesis vault recovers from defaulted credit.

The router is an EIP-2535 Diamond. It can be upgraded through governance until an irreversible `finalize()`
permanently disables upgrades.

The router takes over two roles in the deployed Genesis system from the launch distributor. As the Activation
Registry's consumer, it is called on every Operator transfer and records only a per-Operator transfer counter and time.
As the Fee Receiver's distributor, it collects the pool's fees, splits them between registered Operators and the
treasury, and receives the vault's credit recoveries. The deployed Genesis contracts are used as they are.

Operators earn only after their current owner registers them, and only once the holding period since their last
transfer has passed. When the router next touches a registration, it checks it against the owner and the transfer
nonce it recorded. If the token has been transferred since registration, it forfeits that registration's unclaimed
rewards to the remaining registered Operators.

## Glossary

- **Router Diamond:** the EIP-2535 proxy, at one address, that holds all router state and reward tokens.
- **Operator:** a Statics Genesis NFT, IDs 1–5,555.
- **Operator Collection:** the Statics Genesis ERC-721 contract.
- **Activation Registry:** the Genesis activation registry. It is the source of each Operator's `multiplierBps`, and
  it calls its active consumer on every Operator transfer and activation.
- **Operator Vault:** the Statics Genesis vault. It holds unsold inventory, lends against Operators and never earns.
- **Fee Receiver:** the deployed Statics fee receiver. It collects the canonical STATICS pool's fees and attributes
  them to its active distributor.
- **Launch Distributor:** the deployed Genesis launch distributor, which holds the consumer and distributor roles until
  the Genesis Handoff.
- **Genesis Owner:** the account that owns the deployed Genesis contracts and proposes their role handoffs.
- **Consumer Role:** being the Activation Registry's active consumer.
- **Distributor Role:** being the Fee Receiver's active distributor. The Operator Vault also treats the active
  distributor as its recovery distributor.
- **Genesis Handoff:** the sequence that moves both roles from the Launch Distributor to the Router Diamond.
- **STATICS:** the Statics token, one side of the canonical pool and the asset of Credit Recoveries.
- **Numeraire:** the canonical pool's other asset, WETH.
- **Genesis Fees:** STATICS and Numeraire that the Fee Receiver attributes to the Router Diamond.
- **Operator Share:** the fraction of Genesis Fees, in basis points, indexed for registered Operators. It is 4,000 at
  deployment, the Launch Distributor's live setting.
- **Treasury:** the account that receives Genesis Fees outside the Operator Share.
- **Credit Recovery:** STATICS that the Operator Vault sends its recovery distributor when it takes back the Operator
  of a defaulted credit.
- **Transfer Nonce:** a per-Operator counter that the Router Diamond increments when the Activation Registry reports an
  owner-changing transfer, including vault recovery.
- **Last Transfer Time:** the timestamp of an Operator's most recent owner-changing transfer, as recorded by the Router
  Diamond.
- **Tracking Start:** the timestamp at which the Router Diamond last accepted the Consumer Role.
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
- **Authority:** the governance account that controls Diamond cuts and configuration: the router timelock, and later a
  DAO.
- **Asset Manager:** the Authority, or an account the Authority designates for fast reward-asset registration and
  enablement.
- **Finalization:** permanently disabling Diamond cuts.
- **Rehearsal Fork:** a local Anvil fork of Robinhood Chain at a recorded block, started and owned by one rehearsal
  run. Nothing it does reaches the chain.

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
6. After Finalization, THE Router Diamond SHALL keep the configuration powers listed in Requirements 4, 12, 13 and
   20.7, unless the Authority renounces them explicitly.
7. THE Authority SHALL be able to renounce authority only after Finalization.
8. After Finalization, THE Router Diamond SHALL reject a selector change made through its shared cut logic by any
   facet, not only through `diamondCut`.
9. Before `finalize()` executes, the installed facets, their selectors and their runtime code SHALL be confirmed to
   match the release build (Requirement 19.7).

### Requirement 3: Initialization and External Dependencies

**User Story:** As a deployer, I want the router's dependencies read from the deployed Genesis system at
initialization, so that the router cannot be wired to contracts that disagree with each other.

#### Acceptance Criteria

1. Initialization SHALL take only the Operator Collection, the Fee Receiver, the Treasury and the Operator Share.
2. THE Router Diamond SHALL read the Activation Registry and Operator Vault from the collection (`activationRegistry()`
   and `vault()`), and STATICS and the Numeraire from the Fee Receiver (`statics()` and `numeraire()`), and SHALL
   record them once.
3. IF the Treasury is the zero address or the Router Diamond, or the Operator Share exceeds 10,000 basis points, THEN
   initialization SHALL revert.
4. THE Router Diamond SHALL NOT expose any function that changes the recorded dependencies after initialization.
5. IF initialization is attempted a second time, THEN THE Router Diamond SHALL revert.
6. Initialization SHALL NOT register any Reward Asset.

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
3. IF Tracking Start is zero, or the Router Diamond does not hold the Consumer Role, THEN registration SHALL revert.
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
10. Before creating any Registration, THE Router Diamond SHALL collect Genesis Fees under Requirement 20.3, so no new
    Registration shares in fees attributed before it. A batch SHALL collect once.

### Requirement 7: Registration Validity

**User Story:** As an Operator holder, I want rewards to follow only the account that registered and still holds the
Operator, so that a sale or round trip cannot carry earnings to anyone else.

#### Acceptance Criteria

1. THE Router Diamond SHALL treat a Registration as valid only while its stored owner matches the live `ownerOf`, its
   stored Transfer Nonce matches the recorded Transfer Nonce, and its stored Weight does not exceed the live
   `multiplierBps`.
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
7. Vault recovery SHALL be treated as an owner-changing transfer: a defaulted borrower's Registration is processed like
   any other Stale Registration, and its unclaimed rewards are forfeited.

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
4. Before raising a Weight, THE Router Diamond SHALL collect Genesis Fees under Requirement 20.3. A call that raises
   several Weights SHALL collect at most once.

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
4. FOR each Reward Asset, the following SHALL equal the total credited through deposits, indexed Genesis Fees and
   Credit Recoveries: amount claimed or migrated, plus amount claimable, plus Held Forfeitures, plus expired liability,
   plus unindexed remainder.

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

**User Story:** As a registered Operator holder, I want to keep claiming if the Genesis Owner moves the Consumer Role
away from the router, so that my rewards are never frozen by a role change.

#### Acceptance Criteria

1. IF the Router Diamond does not hold the Consumer Role, THEN new registrations SHALL revert.
2. WHILE the Router Diamond does not hold the Consumer Role, claims and syncs SHALL continue, judging validity by the
   owner, the recorded Transfer Nonce (which no longer advances) and `multiplierBps`.
3. THE Router Diamond SHALL expose a view reporting whether transfer tracking is currently available.
4. WHEN the Router Diamond accepts the Consumer Role again, Tracking Start SHALL move to that time, so every Operator
   matures again before it can be registered.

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
   - Maturity Delay changes, Authority transfers and Finalization;
   - Consumer and Distributor Role acceptance and recorded transfers;
   - Genesis Fee collection, Credit Recoveries and recovery migration;
   - Operator Share and Treasury changes.
2. THE Router Diamond SHALL expose, per Operator: its Registration, whether it is valid, its earliest registration
   time, its recorded Transfer Nonce and Last Transfer Time, and its pending rewards per asset.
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

### Requirement 18: Activation Registry Consumer

**User Story:** As an Operator holder, I want every transfer reported to the router with as little work as possible,
so that transfers are detected without the router ever making a transfer fail.

#### Acceptance Criteria

1. THE Router Diamond SHALL implement `onGenesisTransition(uint256,address,address,uint16,uint16)` and SHALL accept it
   only from the Activation Registry.
2. WHEN the previous and next owners differ, THE Router Diamond SHALL increment the Operator's Transfer Nonce and set
   its Last Transfer Time to the block time. WHEN they are equal, as on an activation, it SHALL change nothing.
3. THE callback SHALL make no external call, settle nothing and take no reentrancy lock, so its cost does not depend on
   the number of Reward Assets and an open router call cannot make an Operator transfer revert.
4. A Transfer Nonce SHALL never decrease.
5. ANY account SHALL be able to complete a consumer handoff that the Activation Registry's owner proposed to the Router
   Diamond. Completing it SHALL set Tracking Start to that time.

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
5. THE deployment SHALL target Robinhood Chain, chain ID 4663, and SHALL be rehearsed on a mainnet fork first,
   including the Genesis Handoff against the deployed Genesis contracts.
6. THE final deployment record SHALL be written only after the Diamond's creation transaction input and every
   deployed contract's runtime code match the metadata-checked release build, and the Router Diamond reports the
   recorded dependencies, Treasury and Operator Share. It SHALL NOT require the Genesis roles, which move only after
   verification.
7. THE deployment tooling SHALL provide a read-only check, run before `finalize()` executes, that passes only when the
   Router Diamond is unfinalized, every installed facet's runtime code equals a distinct release facet, every release
   facet is installed, the loupe routes exactly each facet's release selectors to it, the dependencies match the final
   deployment record and the Router Diamond holds both the Consumer and Distributor Roles.
8. Before any cut executes, it SHALL pass the upgrade check of Requirement 23.10 on a fork of the current block. A cut
   that breaks the transfer callback would make every Operator transfer revert.

### Requirement 20: Genesis Fee Distribution

**User Story:** As an Operator holder, I want the Operator Share of the canonical pool's fees paid through the router,
so that registered Operators earn pool revenue alongside contributor deposits.

#### Acceptance Criteria

1. ANY account SHALL be able to complete a distributor handoff that the Fee Receiver's owner proposed to the Router
   Diamond.
2. ANY account SHALL be able to collect Genesis Fees.
3. WHEN collecting, THE Router Diamond SHALL ask the Fee Receiver to harvest the pool while the Router Diamond holds
   the Distributor Role, SHALL continue if that harvest fails, and SHALL then claim its whole STATICS and Numeraire
   attribution.
4. THE Router Diamond SHALL require each claim to report and deliver exactly the attributed amount.
5. FOR each claimed asset, WHEN the asset is a registered Reward Asset with deposits enabled and Total Weight is
   nonzero, THE Router Diamond SHALL index the Operator Share of the amount, rounded down, through the Reward Index and
   SHALL send the rest to the Treasury. Otherwise it SHALL send the whole amount to the Treasury.
6. Indexed Genesis Fees SHALL be subject to the same liability cap as deposits.
7. THE Authority SHALL be able to set the Operator Share, at most 10,000 basis points, and the Treasury, which SHALL NOT
   be the zero address or the Router Diamond. Changing the Operator Share SHALL first collect Genesis Fees, so fees
   attributed before the change are split at the old share.

### Requirement 21: Credit Recovery Distribution

**User Story:** As an Operator holder, I want STATICS recovered from defaulted Genesis credit to go to registered
Operators, so that recovery value stays with the Operators.

#### Acceptance Criteria

1. THE Router Diamond SHALL implement the recovery-distributor interface that the Operator Vault and Fee Receiver call:
   `genesisRecoveryVault`, `genesisRecoveryAsset`, `genesisRecoveryReady`, `pendingGenesisRecovery`,
   `checkpointGenesisRecovery`, `accrueGenesisRecovery`, `acceptPendingGenesisRecovery` and
   `migratePendingGenesisRecovery`.
2. `genesisRecoveryReady()` SHALL return true only while the Router Diamond holds the Distributor Role.
3. ONLY the Operator Vault SHALL be able to report a Credit Recovery. IF the reported amount is zero or exceeds the
   STATICS the Router Diamond holds above its STATICS liability, THEN the report SHALL revert.
4. WHEN STATICS is a registered Reward Asset with deposits enabled, THE Router Diamond SHALL credit a Credit Recovery
   in full through the Reward Index, holding it as a Held Forfeiture while Total Weight is zero. Otherwise it SHALL
   send it to the Treasury.
5. ONLY the Fee Receiver's active distributor, other than the Router Diamond, and only while the Router Diamond is the
   Fee Receiver's pending distributor, SHALL be able to hand the Router Diamond pending recovery. That holds only while
   the Fee Receiver hands the Distributor Role to the Router Diamond. It SHALL be booked as in 21.3 and 21.4.
6. ONLY the Fee Receiver SHALL be able to migrate the Router Diamond's pending recovery to a successor distributor.
   WHILE Total Weight is zero, migration SHALL transfer the whole STATICS Held Forfeiture, remove it from the STATICS
   liability, and notify the successor. WHILE Total Weight is nonzero, the held STATICS belongs to registered Operators:
   migration SHALL release it into the Reward Index and transfer nothing.
7. `pendingGenesisRecovery()` SHALL report what a migration would transfer: the STATICS Held Forfeiture while Total
   Weight is zero, and zero otherwise.

### Requirement 22: Genesis Handoff

**User Story:** As the Genesis Owner, I want both roles moved from the Launch Distributor to the router in one
reviewed sequence, so that no transfer, fee or recovery is lost between them.

#### Acceptance Criteria

1. THE Genesis Handoff SHALL run, in order: propose the Router Diamond as the Fee Receiver's distributor; the Router
   Diamond accepts; finalize the Launch Distributor's rewards; propose the Router Diamond as the Activation Registry's
   consumer; the Router Diamond accepts.
2. THE Genesis Handoff SHALL start only after every deployed router contract has full-match explorer verification,
   and after STATICS and the Numeraire are registered as Reward Assets.
3. Fees attributed before the Router Diamond accepts the Distributor Role SHALL stay with the Launch Distributor, and
   its pending recovery SHALL move to the Router Diamond.
4. THE Fee Receiver activates each distributor only once, so a Router Diamond that loses the Distributor Role SHALL
   NOT expect to regain it.

### Requirement 23: Adversarial Fork Rehearsal

**User Story:** As a reviewer, I want the release deployed with the real tooling and attacked with mined transactions
on a fork of Robinhood Chain, so that the evidence shows how the router, the deployment tooling and the deployed
Genesis contracts behave together under hostile use.

#### Acceptance Criteria

1. THE rehearsal SHALL write only to a Rehearsal Fork it started, after checking on every write that the endpoint is
   numeric loopback HTTP, the client is Anvil, the chain ID is 4663, the fork block's hash is the recorded one and the
   run's ownership marker is present. It SHALL never print or record an RPC value.
2. THE rehearsal SHALL deploy the Router Diamond with the release deployment script and write the final deployment
   record with the finalizer, both pointed at the Rehearsal Fork, and SHALL require every deployed contract's runtime
   code to equal the metadata-checked release build. It SHALL write nothing into the repository's deployment records.
3. THE rehearsal SHALL run the Genesis Handoff as the deployment runbook's five calls, and SHALL send every Authority
   action through the deployed router timelock with its 24-hour delay. It SHALL impersonate only the Genesis Owner,
   Operator owners and accounts it creates, and SHALL never replace the code or storage of a deployed contract.
4. EVERY expected failure SHALL be mined as a reverted transaction whose root call returns the expected error, and
   the router's books, balances and Total Weight SHALL be unchanged by it. A failure that only a deployed Genesis
   contract could cause SHALL be checked with a recorded call, because those contracts never send rehearsal
   transactions.
5. THE rehearsal SHALL attack at least:
   - registration by a non-owner, by the Operator Vault, before maturity and twice, and oversized and duplicate
     batches;
   - a purchase or activation timed just before a deposit or a fee collection, and re-registration of a bought Stale
     Registration;
   - sales, round trips, returns to the Operator Vault and a real credit default;
   - fee-on-transfer, false-returning, blocking and reentrant reward tokens;
   - donations, surplus recovery, claim-only assets and expiry;
   - every role function called by a stranger;
   - the Consumer and Distributor Roles moving away from the Router Diamond;
   - cuts that remove a required selector, install the Diamond as a facet, come from anyone but the Authority, execute
     before the timelock delay or follow Finalization.
6. AFTER every successful state change, the rehearsal SHALL check, for every Reward Asset, that the router's balance
   covers its liability and that added rewards equal claimed plus liability plus expired; that Total Weight equals the
   sum of all 5,555 Operators' Weights; and that no Operator's pending rewards, summed with Held Forfeiture, exceed the
   liability. Every fee collection SHALL split exactly by the Operator Share.
7. A seeded sequence of at least 160 steps SHALL keep its state between steps and check the same invariants after each
   one. A shorter run SHALL be reported as diagnostic.
8. THE rehearsal SHALL record, for every selector the loupe reports, the successful transactions, committed nested
   calls and recorded reads that exercised it. Installation SHALL NOT count as coverage, and every selector SHALL be
   exercised.
9. THE evidence SHALL be kept in an ignored, owner-only directory per run and SHALL be checkable offline without a
   fork. A run from uncommitted source SHALL be reported as diagnostic. Only a summary SHALL be committed.
10. THE rehearsal SHALL provide an upgrade check that takes a proposed cut, executes it through the router timelock on a
    Rehearsal Fork, and then requires an Operator transfer, a registration, a deposit, a fee collection and a claim to
    succeed through the upgraded router. A cut that makes Operator transfers revert SHALL fail the check.

## Non-Goals

- Migrating V1 state. V1 holds no balances.
- Bootstrapping or automatically enrolling Operators, including carrying over Launch Distributor registrations.
- Settlement or any external call inside the transfer callback.
- Streaming deposits over time.
- Crediting the previous owner on transfer, including a defaulted borrower on vault recovery. Unclaimed rewards are
  forfeited, so owners claim before selling.
- Holding Genesis Fees for Operators while none are registered.
- Any change to the deployed Genesis contracts.
- A global pause.
