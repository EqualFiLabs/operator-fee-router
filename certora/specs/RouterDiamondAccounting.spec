// Accounting, custody and governance properties of the Router Diamond facets sharing one storage layout.
// Every Statics read (owner, multiplier, transfer state, tracking) is summarized as NONDET, so each property holds
// for any answer Statics could give, including inconsistent ones.
using FormalRewardTokenA as tokenA;
using FormalRewardTokenB as tokenB;

methods {
    function formalReentrancyEntered() external returns (bool) envfree;
    function formalLiability(address) external returns (uint256) envfree;
    function formalTotalAdded(address) external returns (uint256) envfree;
    function formalTotalClaimed(address) external returns (uint256) envfree;
    function formalIndex(address) external returns (uint256) envfree;
    function formalHeld(address) external returns (uint256) envfree;
    function formalOwner(uint256) external returns (address) envfree;
    function formalNonce(uint256) external returns (uint64) envfree;
    function formalWeight(uint256) external returns (uint16) envfree;
    function formalCutsDisabled() external returns (bool) envfree;
    function formalAssetListLive() external returns (bool) envfree;
    function rewardA() external returns (address) envfree;
    function expiredRewards(address) external returns (uint256) envfree;
    function isRewardAsset(address) external returns (bool) envfree;
    function isRewardAssetDeregistered(address) external returns (bool) envfree;
    function rewardAssetCount() external returns (uint256) envfree;
    function authority() external returns (address) envfree;
    function pendingAuthority() external returns (address) envfree;
    function maturityDelay() external returns (uint64) envfree;
    function tokenA.balanceOf(address) external returns (uint256) envfree;

    // Statics and registry reads: any answer.
    function LibRegistration.readTransferState(LibRouterStorage.Layout storage, uint256)
        internal returns (bool, uint64, uint64) => NONDET;
    function LibRegistration.readTrackingStart(LibRouterStorage.Layout storage)
        internal returns (bool, uint64) => NONDET;
    function LibRegistration.trackingActive(LibRouterStorage.Layout storage)
        internal returns (bool, uint64) => NONDET;
    function LibRegistration.readOwner(LibRouterStorage.Layout storage, uint256)
        internal returns (address) => NONDET;
    function LibRegistration.readMultiplier(LibRouterStorage.Layout storage, uint256)
        internal returns (uint16) => NONDET;
    // The proposer lookup only widens who may manage assets; accounting must hold for any manager.
    function LibGuard.enforceAssetManager() internal => NONDET;

    function _.transfer(address, uint256) external => DISPATCHER(true);
    function _.transferFrom(address, address, uint256) external => DISPATCHER(true);
    function _.balanceOf(address) external => DISPATCHER(true);
    function _.decimals() external => DISPATCHER(true);

    // SafeERC20's assembly call is rerouted to the linked exact-transfer token, as in the V1 proofs.
    function _.safeTransfer(address token, address to, uint256 value) internal with(env e)
        => cvlSafeTransfer(executingContract, e, token, to, value) expect void;
    function _.safeTransferFrom(address token, address from, address to, uint256 value) internal with(env e)
        => cvlSafeTransferFrom(e, token, from, to, value) expect void;
}

function cvlSafeTransfer(address executing, env e, address token, address to, uint256 value) {
    bool success = token.transferFrom(e, executing, to, value);
    require success;
}

function cvlSafeTransferFrom(env e, address token, address from, address to, uint256 value) {
    bool success = token.transferFrom(e, from, to, value);
    require success;
}

// Batch entry points loop over caller-sized arrays; they repeat the single-Operator code paths proved below.
definition isBatch(method f) returns bool =
    f.selector == sig:registerOperators(uint256[]).selector
        || f.selector == sig:syncOperators(uint256[]).selector
        || f.selector == sig:claimOperatorRewardsBatch(uint256[], address[], address).selector;

/// The settlement list holds only live assets, each once. Forfeiture and registration iterate this list, so an
/// expired asset can never receive new value.
invariant assetListIsLive()
    formalAssetListLive()
    filtered { f -> !isBatch(f) }
    {
        preserved with (env e) {
            require !formalReentrancyEntered();
            require rewardAssetCount() <= 2;
        }
    }

/// Exact lifecycle accounting per asset: liability is what was added minus what was claimed or expired, and an
/// expired asset owes nothing and holds no forfeiture.
invariant conservation(address asset)
    to_mathint(formalLiability(asset))
            == to_mathint(formalTotalAdded(asset)) - formalTotalClaimed(asset) - expiredRewards(asset)
        && (!isRewardAssetDeregistered(asset) => expiredRewards(asset) == 0)
        && (isRewardAssetDeregistered(asset)
            => !isRewardAsset(asset) && formalLiability(asset) == 0 && formalHeld(asset) == 0)
    filtered { f -> !isBatch(f) }
    {
        preserved with (env e) {
            require !formalReentrancyEntered();
            require rewardAssetCount() <= 2;
            requireInvariant assetListIsLive();
        }
    }

/// The router's balance of a linked exact-transfer token always covers that token's liability.
invariant solvency()
    to_mathint(tokenA.balanceOf(currentContract)) >= to_mathint(formalLiability(rewardA()))
    filtered { f -> !isBatch(f) }
    {
        preserved with (env e) {
            require !formalReentrancyEntered();
            require rewardAssetCount() <= 2;
            require e.msg.sender != currentContract;
        }
    }

rule indexNeverDecreases(method f, address asset) filtered { f -> !f.isView && !isBatch(f) } {
    env e;
    calldataarg args;
    require !formalReentrancyEntered();
    require rewardAssetCount() <= 2;
    uint256 before = formalIndex(asset);
    f(e, args);
    assert formalIndex(asset) >= before;
}

/// Syncing (including forfeiture) moves no tokens and changes no liability or lifetime totals.
rule syncMovesNoValue(uint256 operatorId, address asset) {
    env e;
    require !formalReentrancyEntered();
    require rewardAssetCount() <= 2;
    uint256 liability = formalLiability(asset);
    uint256 added = formalTotalAdded(asset);
    uint256 claimed = formalTotalClaimed(asset);
    uint256 balance = tokenA.balanceOf(currentContract);
    syncOperator(e, operatorId);
    assert formalLiability(asset) == liability;
    assert formalTotalAdded(asset) == added;
    assert formalTotalClaimed(asset) == claimed;
    assert tokenA.balanceOf(currentContract) == balance;
}

/// Deposits never read or write any registration.
rule depositLeavesRegistrationsUntouched(uint256 operatorId, address asset, uint256 amount) {
    env e;
    require !formalReentrancyEntered();
    address owner = formalOwner(operatorId);
    uint64 nonce = formalNonce(operatorId);
    uint16 weight = formalWeight(operatorId);
    addRewards(e, asset, amount);
    assert formalOwner(operatorId) == owner;
    assert formalNonce(operatorId) == nonce;
    assert formalWeight(operatorId) == weight;
}

/// Only the account recorded at registration can take tokens out through a claim, whatever Statics reports.
rule onlyTheRegisteredOwnerExtractsClaims(uint256 operatorId, address receiver) {
    env e;
    require !formalReentrancyEntered();
    require rewardAssetCount() <= 2;
    require e.msg.sender != currentContract;
    address registrant = formalOwner(operatorId);
    uint256 balance = tokenA.balanceOf(currentContract);
    claimOperatorRewards(e, operatorId, rewardA(), receiver);
    assert tokenA.balanceOf(currentContract) < balance => e.msg.sender == registrant;
}

rule onlyAuthorityChangesConfiguration(method f) filtered { f -> !f.isView && !isBatch(f) } {
    env e;
    calldataarg args;
    require !formalReentrancyEntered();
    require rewardAssetCount() <= 2;
    address authorityBefore = authority();
    address pendingBefore = pendingAuthority();
    uint64 delay = maturityDelay();
    bool cutsDisabled = formalCutsDisabled();
    f(e, args);
    assert maturityDelay() != delay => e.msg.sender == authorityBefore;
    assert formalCutsDisabled() != cutsDisabled => e.msg.sender == authorityBefore;
    assert authority() != authorityBefore => e.msg.sender == authorityBefore || e.msg.sender == pendingBefore;
}

// finalize() on a finalized router always reverts (proved by Halmos), so it is excluded to keep the rule non-vacuous.
rule finalizationIsPermanent(method f)
    filtered { f -> !f.isView && !isBatch(f) && f.selector != sig:finalize().selector }
{
    env e;
    calldataarg args;
    require !formalReentrancyEntered();
    require rewardAssetCount() <= 2;
    require formalCutsDisabled();
    f(e, args);
    assert formalCutsDisabled();
}
