"""Scenario phases of the Router Diamond fork rehearsal. Every write goes through the Campaign's guarded sender."""
import json
from pathlib import Path
import random
import subprocess
import sys

from rehearse import (B, BPS, CANDIDATE, COLLECTION_SIZE, DELAY, FACETS, FINAL_RECORD, MATURITY, MAX_LIABILITY,
                      RAY, RELEASE, ZERO, Z32, Campaign, RehearsalFailure, address, append, array, command, dump,
                      local_url, redact, rpc, selector, tool_env, words)
import upgrade

S, W = B['statics'], B['weth']
FINALIZER = 'script/finalize-diamond-deployment.py'
STEPS_REQUIRED = 160
SOAK_ACTIONS = ('deposit', 'claim', 'sale', 'round trip', 'sync', 'register', 'fees', 'time', 'donation',
                'unauthorized', 'batch claim')


class Rehearsal(Campaign):
    """The full run: deployment, handoff, the main line of attacks, isolated scenarios and coverage."""

    def __init__(self, args, kind='run'):
        super().__init__(args, kind)
        self.approved = set()
        self.ids = []

    def save_state(self):
        return (set(self.approved), list(self.ids))

    def restore_state(self, state):
        self.approved, self.ids = set(state[0]), list(state[1])

    def exercise(self):
        self.deployment()
        self.before_handoff()
        self.handoff()
        self.registration()
        self.deposits_and_claims()
        self.transfers()
        self.pool_fees()
        self.credit_default()
        self.hostile_tokens()
        self.soak()
        with self.isolated('64 reward assets'):
            self.capacity()
        with self.isolated('consumer role away'):
            self.consumer_away()
        with self.isolated('distributor role away, Operators registered'):
            self.distributor_away_registered()
        with self.isolated('distributor role away to a second router'):
            self.distributor_away_to_router()
        with self.isolated('cuts and the upgrade check'):
            self.cuts()
        with self.isolated('authority, finalization and renouncing'):
            self.authority()
        self.coverage()

    # ------------------------------------------------------------------
    # Helpers
    # ------------------------------------------------------------------

    def tool(self, args, rpc_url=None):
        """Runs repository tooling from the exported source, pointed only at the owned fork."""
        extra = {'FOUNDRY_OUT': str(self.out), 'FOUNDRY_CACHE_PATH': str(self.run / 'cache')}
        if rpc_url:
            local_url(rpc_url)
            extra['ROBINHOOD_MAINNET'] = rpc_url
        self.guard()
        result = subprocess.run([str(a) for a in args], cwd=self.source, env=tool_env(extra), text=True,
                                capture_output=True)
        output = redact(result.stdout + result.stderr)
        append(self.run / 'tools.jsonl', {'phase': self.phase, 'branch': self.branch,
                                          'command': [Path(str(a)).name if i < 2 else str(a)
                                                      for i, a in enumerate(args)],
                                          'exitCode': result.returncode, 'output': output[-4000:]})
        return result.returncode, output

    def finalizer(self, *args):
        return self.tool([sys.executable, '-I', FINALIZER, *args], rpc_url=self.url)

    def before_finalize(self, passes, reason=None):
        code, output = self.finalizer('--before-finalize', self.source / FINAL_RECORD)
        if passes:
            self.check('pre-finalize check passes', code == 0 and 'matches the release build' in output,
                       output=output[-400:])
        else:
            self.check('pre-finalize check fails: ' + reason, code == 1 and reason in output, output=output[-400:])

    def find_free(self, count, start=1, max_tier=4, exclude=()):
        """Unlocked Operators held outside the vault by distinct accounts without code."""
        found, seen = [], {a.lower() for a in exclude} | {v.lower() for v in self.actor.values()}
        while len(found) < count and start <= COLLECTION_SIZE:
            output = self.raw_view(self.probe, self.data(
                'freeOperators(address,address,address,uint256,uint256,uint8)', B['collection'], B['registry'],
                B['vault'], start, 64, max_tier))
            ws = words(output)
            ids, owners, multipliers = array(ws, ws[0]), array(ws, ws[1]), array(ws, ws[2])
            if not ids:
                break
            for operator, owner, multiplier in zip(ids, owners, multipliers):
                owner = address(owner)
                registered = address(self.view(self.router, 'registrationOf(uint256)', operator)[0])
                if owner.lower() in seen or registered != ZERO or operator in self.ids:
                    continue
                seen.add(owner.lower())
                found.append(operator)
                if len(found) == count:
                    break
            start = ids[-1] + 1
        self.check(f'{count} free Operators found', len(found) == count, found=found)
        for operator in found:
            self.impersonate(self.owner_of(operator))
        self.ids += found
        return found

    def counterparty(self, owner, *roles):
        """The first actor among `roles` that is not `owner`, so a transfer really changes the owner."""
        return next(self.actor[role] for role in roles if self.actor[role].lower() != owner.lower())

    def transfer(self, operator, to, error=None):
        owner = self.owner_of(operator)
        self.impersonate(owner)
        before = self.view(self.router, 'genesisTransferState(uint256)', operator)
        tracking = self.one(self.router, 'transferTrackingAvailable()')
        sig = 'transferFrom(address,address,uint256)'
        if error:
            return self.fail(B['collection'], sig, owner, to, operator, sender=owner, error=error)
        receipt = self.send(B['collection'], sig, owner, to, operator, sender=owner, label='Operator transfer')
        after = self.view(self.router, 'genesisTransferState(uint256)', operator)
        if tracking:
            self.check('transfer advances the nonce and records the time',
                       after[0] == before[0] + 1 and after[1] == int(rpc(self.url, 'eth_getBlockByNumber', [
                           receipt['blockNumber'], False])['timestamp'], 16), before=before, after=after)
            self.note_gas('Operator transfer, router as consumer', int(receipt['gasUsed'], 16))
        else:
            self.check('no nonce while the consumer role is away', after == before)
        if to.lower() not in (B['vault'].lower(),):
            self.impersonate(to)
        return receipt

    def register(self, operator, sender=None, error=None):
        owner = sender or self.owner_of(operator)
        self.impersonate(owner)
        if error:
            return self.fail(self.router, 'registerOperator(uint256)', operator, sender=owner, error=error)
        receipt = self.send(self.router, 'registerOperator(uint256)', operator, sender=owner)
        stored = self.view(self.router, 'registrationOf(uint256)', operator)
        nonce = self.view(self.router, 'genesisTransferState(uint256)', operator)[0]
        multiplier = self.one(B['registry'], 'multiplierBps(uint256)', operator)
        self.check('registration stores owner, nonce and live multiplier',
                   address(stored[0]) == owner.lower() and stored[1] == nonce and stored[2] == multiplier
                   and self.one(self.router, 'effectiveWeight(uint256)', operator) == multiplier
                   and self.status(operator) == 1)
        self.check('new registration starts with nothing pending',
                   all(self.one(self.router, 'pendingOperatorRewards(uint256,address)', operator, a) == 0
                       for a in self.assets()))
        self.note_gas('registration', int(receipt['gasUsed'], 16))
        return receipt

    def ensure_registered(self, count, exclude=()):
        """At least `count` valid registrations, registering free Operators when earlier steps left too few."""
        valid = [i for i in self.ids if self.status(i) == 1 and i not in exclude]
        if len(valid) >= count:
            return valid[:count]
        fresh = self.find_free(count - len(valid), start=max(self.ids) + 1)
        if any(self.one(self.router, 'eligibleAt(uint256)', i) > self.now() for i in fresh):
            self.warp(MATURITY)
        for operator in fresh:
            self.register(operator)
        return valid + fresh

    def approve(self, asset, owner, spender):
        if (asset.lower(), owner.lower(), spender.lower()) not in self.approved:
            self.send(asset, 'approve(address,uint256)', spender, 2**256 - 1, sender=owner)
            self.approved.add((asset.lower(), owner.lower(), spender.lower()))

    def wrap(self, account, amount):
        self.impersonate(account)
        self.send(W, 'deposit()', sender=account, value=amount)

    def deposit(self, asset, amount, sender=None):
        sender = sender or self.actor['contributor']
        if asset.lower() == W.lower() and self.balance(W, sender) < amount:
            self.wrap(sender, amount + 10**20)
        self.approve(asset, sender, self.router)
        before, weight = self.book(asset), self.one(self.router, 'totalEffectiveWeight()')
        balance, held = self.balance(asset, self.router), before[5]
        self.send(self.router, 'addRewards(address,uint256)', asset, amount, sender=sender)
        after = self.book(asset)
        self.check('deposit books exactly the amount', after[2] == before[2] + amount and after[4] == before[4] + amount
                   and self.balance(asset, self.router) == balance + amount, asset=asset)
        if held == 0 and before[6] == 0:
            index, remainder = divmod(amount * RAY + before[1], weight)
            self.check('deposit index math', after[0] == before[0] + index and after[1] == remainder, asset=asset)
        else:
            self.check('deposit releases held forfeiture', after[5] == 0 and after[0] > before[0], asset=asset)

    def claim(self, operator, asset, receiver=None, sender=None):
        owner = sender or self.owner_of(operator)
        receiver = receiver or owner
        self.impersonate(owner)
        expected = self.one(self.router, 'pendingOperatorRewards(uint256,address)', operator, asset)
        before = self.balance(asset, receiver)
        receipt = self.send(self.router, 'claimOperatorRewards(uint256,address,address)', operator, asset, receiver,
                            sender=owner)
        self.check('claim pays exactly the pending amount', self.balance(asset, receiver) - before == expected,
                   expected=expected)
        return expected

    def pending(self, operator, asset):
        return self.one(self.router, 'pendingOperatorRewards(uint256,address)', operator, asset)

    def status(self, operator):
        return self.one(self.router, 'registrationStatus(uint256)', operator)

    def sync(self, operator, expect=None):
        receipt = self.send(self.router, 'syncOperator(uint256)', operator, sender=self.actor['keeper'])
        result = words(self.records[-1]['trace'].get('output', '0x'))[0]
        if expect is not None:
            names = ('NotRegistered', 'Unchanged', 'Upgraded', 'Forfeited')
            self.check('sync result: ' + names[expect], result == expect, result=names[result])
        return receipt

    def swap(self, trader, weth_for_statics, amount):
        token_in, token_out = (W, S) if weth_for_statics else (S, W)
        key = f"({W},{S},{upgrade.POOL_FEE},{upgrade.POOL_TICK_SPACING},{B['poolHooks']})"
        params = command(['cast', 'abi-encode', 'f(((address,address,uint24,int24,address),bool,uint128,uint128,'
                          'uint256,bytes))', f'({key},{str(weth_for_statics).lower()},{amount},0,0,0x)'])
        settle = command(['cast', 'abi-encode', 'f(address,uint256)', token_in, amount])
        take = command(['cast', 'abi-encode', 'f(address,uint256)', token_out, 0])
        actions = command(['cast', 'abi-encode', 'f(bytes,bytes[])', '0x060c0f', f'[{params},{settle},{take}]'])
        self.send(B['universalRouter'], 'execute(bytes,bytes[],uint256)', '0x10', f'[{actions}]',
                  self.now() + 3600, sender=trader, label='pool swap')

    def trader_ready(self):
        trader = self.actor['trader']
        for token in (W, S):
            self.approve(token, trader, B['permit2'])
            key = ('permit2', token.lower())
            if key not in self.approved:
                self.send(B['permit2'], 'approve(address,address,uint160,uint48)', token, B['universalRouter'],
                          2**160 - 1, 2**48 - 1, sender=trader)
                self.approved.add(key)
        return trader

    def generate_fees(self, weth):
        """A round trip through the canonical pool, so it accrues fees in both assets."""
        trader = self.trader_ready()
        self.wrap(trader, weth)
        self.swap(trader, True, weth)
        self.swap(trader, False, self.balance(S, trader))

    def buy_statics(self, account, amount):
        trader = self.trader_ready()
        amount_in = 10**18
        while self.balance(S, trader) < amount:
            self.wrap(trader, amount_in)
            self.swap(trader, True, amount_in)
            amount_in *= 2
        self.send(S, 'transfer(address,uint256)', account, self.balance(S, trader), sender=trader)

    def harvest(self, label='fee collection'):
        receipt = self.send(self.router, 'harvestGenesisFees()', sender=self.actor['keeper'], label=label)
        amounts = words(self.records[-1]['trace'].get('output', '0x'))
        self.note_gas('fee collection', int(receipt['gasUsed'], 16))
        return amounts[0], amounts[1]

    def register_asset(self, asset, error=None, sender=None):
        sender = sender or B['safe']
        if error:
            return self.fail(self.router, 'registerRewardAsset(address)', asset, sender=sender, error=error)
        self.send(self.router, 'registerRewardAsset(address)', asset, sender=sender)
        self.check('asset registered and taking deposits',
                   self.one(self.router, 'isRewardAsset(address)', asset) == 1
                   and self.one(self.router, 'rewardAssetEnabled(address)', asset) == 1)

    def synthetic(self, decimals=18, contract='RehearsalToken'):
        if contract == 'RehearsalToken':
            return self.deploy(contract, 'constructor(uint8)', decimals)
        return self.deploy(contract)

    # ------------------------------------------------------------------
    # Deployment
    # ------------------------------------------------------------------

    def deployment(self):
        self.begin('release deployment with the real tooling')
        deployer = self.actor['deployer']
        extra = {'OPERATOR_ROUTER_DEPLOYER': deployer}
        self.guard()
        result = subprocess.run(
            ['forge', 'script', 'script/DeployOperatorFeeRouterDiamond.s.sol:DeployOperatorFeeRouterDiamond',
             '--rpc-url', self.url, '--unlocked', '--sender', deployer, '--broadcast', '--slow'],
            cwd=self.source, text=True, capture_output=True,
            env=tool_env({'FOUNDRY_OUT': str(self.out), 'FOUNDRY_CACHE_PATH': str(self.run / 'cache'), **extra}))
        (self.run / 'deploy-script.log').write_text(redact(result.stdout + result.stderr))
        self.check('deployment script succeeds against the fork', result.returncode == 0)
        broadcast = json.loads((self.source / 'broadcast/DeployOperatorFeeRouterDiamond.s.sol/4663/'
                                'run-latest.json').read_text())
        created = {}
        for tx in broadcast['transactions']:
            self.check('deployment script only creates contracts', tx['transactionType'] == 'CREATE')
            record = self.adopt(tx['hash'], 'deployment script: ' + tx['contractName'])
            created[tx['contractName']] = (record['receipt']['contractAddress'], tx['hash'])
        self.check('deployment script creates the ten release contracts', set(created) == set(RELEASE),
                   created=sorted(created))
        candidate = json.loads((self.source / CANDIDATE).read_text())
        self.candidate = candidate
        diamond, diamond_tx = created['OperatorFeeRouterDiamond']
        self.check('candidate names the created Diamond', candidate['diamond'].lower() == diamond.lower())
        for name in FACETS:
            self.check('candidate names the created facet: ' + name,
                       candidate['facets'][name]['address'].lower() == created[name][0].lower())
        for name, (where, _) in created.items():
            code = rpc(self.url, 'eth_getCode', [where, 'latest'])
            artifact = self.artifact(name)
            self.check('runtime equals the release build: ' + name,
                       code.lower() == artifact['deployedBytecode']['object'].lower())
            self.deployments[where.lower()] = {'contract': name, 'runtimeHash': command(['cast', 'keccak', code])}
        dump(self.run / 'deployments.json', self.deployments)

        code, output = self.finalizer(diamond_tx, self.source / CANDIDATE)
        self.check('finalizer writes the final record', code == 0 and 'Wrote' in output, output=output[-400:])
        record = json.loads((self.source / FINAL_RECORD).read_text())
        receipt = self.records[[r['label'] for r in self.records].index(
            'deployment script: OperatorFeeRouterDiamond')]['receipt']
        self.check('final record carries the mined receipt',
                   record['deploymentReceipt']['transactionHash'] == diamond_tx
                   and record['deploymentReceipt']['blockHash'] == receipt['blockHash'])
        self.tampered_candidates(candidate, diamond_tx, created)

        self.router = diamond
        self.routers.append(diamond)
        self.release_routers.append(diamond)
        installed = self.addresses(diamond, 'facetAddresses()')
        self.check('loupe lists exactly the eight release facets',
                   sorted(installed) == sorted(candidate['facets'][n]['address'].lower() for n in FACETS))
        for name in FACETS:
            facet = candidate['facets'][name]
            ws = self.view(diamond, 'facetFunctionSelectors(address)', facet['address'])
            routed = ['0x' + f'{w:064x}'[:8] for w in array(ws, ws[0])]
            self.check('loupe routes the release selectors: ' + name,
                       routed == [s.lower() for s in facet['selectors']])
            for sel in facet['selectors']:
                self.check('selector routes to its facet', address(self.one(diamond, 'facetAddress(bytes4)', sel))
                           == facet['address'].lower(), selector=sel)
        self.view(diamond, 'facets()')
        for interface in ('0x01ffc9a7', '0x1f931c1c', '0x48e2b093'):
            self.check('supports interface ' + interface,
                       self.one(diamond, 'supportsInterface(bytes4)', interface) == 1)
        expected = {'authority()': int(B['timelock'], 16), 'pendingAuthority()': 0, 'finalized()': 0,
                    'maturityDelay()': MATURITY, 'operatorCollection()': int(B['collection'], 16),
                    'activationRegistry()': int(B['registry'], 16), 'operatorVault()': int(B['vault'], 16),
                    'feeReceiver()': int(B['feeReceiver'], 16), 'genesisTreasury()': int(B['treasury'], 16),
                    'genesisRewardShareBps()': 4000, 'rewardAssetCount()': 0, 'totalEffectiveWeight()': 0,
                    'transferTrackingAvailable()': 0, 'genesisRecoveryReady()': 0,
                    'genesisTransferTrackingStartedAt()': 0, 'bootstrapFinalized()': 1,
                    'genesisRecoveryVault()': int(B['vault'], 16), 'genesisRecoveryAsset()': int(S, 16),
                    'pendingGenesisRecovery()': 0}
        for sig, value in expected.items():
            self.check('deployed state ' + sig, self.one(diamond, sig) == value)
        for sig in ('RAY()', 'COLLECTION_SIZE()', 'MAX_REWARD_ASSETS()', 'MAX_REWARD_ASSET_DECIMALS()',
                    'MAX_OUTSTANDING_REWARD_UNITS()', 'MIN_MULTIPLIER_BPS()', 'MAX_MULTIPLIER_BPS()',
                    'MIN_MATURITY_DELAY()', 'MAX_MATURITY_DELAY()', 'MAX_OPERATOR_BATCH()'):
            self.view(diamond, sig)
        self.before_finalize(False, 'Genesis consumer role mismatch')
        self.audit('deployment')

    def tampered_candidates(self, candidate, diamond_tx, created):
        """The finalizer must refuse a candidate that disagrees with the chain, and write nothing."""
        folder = self.run / 'tampered'
        folder.mkdir()
        facet = FACETS[5]
        cases = {
            'share': (dict(candidate, genesisRewardShareBps=5000), diamond_tx, 'creation input differs'),
            'treasury': (dict(candidate, treasury=self.actor['stranger']), diamond_tx, 'creation input differs'),
            'facet code': (dict(candidate, facets=dict(candidate['facets'], **{facet: dict(
                candidate['facets'][facet], codehash='0x' + '11' * 32)})), diamond_tx, 'runtime code hash mismatch'),
            'transaction': (candidate, created['OperatorFacet'][1], 'deployed Diamond address mismatch'),
        }
        for name, (tampered, tx, reason) in cases.items():
            path = folder / f'{name.replace(" ", "-")}.json'
            path.write_text(json.dumps(tampered))
            code, output = self.finalizer(tx, path)
            self.check('finalizer rejects a tampered candidate: ' + name, code == 1 and reason in output,
                       output=output[-300:])
        self.check('rejected candidates write no record', not (folder / 'operator-fee-router-diamond.json').exists())

    # ------------------------------------------------------------------
    # Before and during the Genesis Handoff
    # ------------------------------------------------------------------

    def before_handoff(self):
        self.begin('before the Genesis Handoff')
        r, stranger, safe = self.router, self.actor['stranger'], B['safe']
        self.register_asset(S, sender=stranger, error='Unauthorized(address)')
        self.register_asset(S)
        self.register_asset(W)
        self.register_asset(W, error='RewardAssetAlreadyRegistered(address)')
        self.register_asset(stranger, error='AddressHasNoCode(address)')
        operator = self.find_free(1)[0]
        self.register(operator, error='TransferTrackingUnavailable()')
        self.check('no eligibility while tracking is unavailable',
                   self.one(r, 'eligibleAt(uint256)', operator) == 0)
        self.wrap(self.actor['contributor'], 10**20)
        self.approve(W, self.actor['contributor'], r)
        self.fail(r, 'addRewards(address,uint256)', W, 10**18, error='ZeroEffectiveWeight()')
        self.check('fee collection before the handoff moves nothing', self.harvest('fee collection, no role') == (0, 0))
        self.fail(r, 'acceptGenesisDistributorRole()', sender=stranger,
                  error='UnauthorizedPendingDistributor(address)')
        self.fail(r, 'acceptGenesisConsumerRole()', sender=stranger, error='UnauthorizedPendingConsumer(address)')
        self.fail(B['launchDistributor'], 'finalizeLaunchRewards()', sender=safe, error='FeeReceiverStillActive()')
        self.strangers_rejected(stranger)
        for sig, args in (('recoverSurplus(address,address,uint256)', (W, safe, 1)),
                          ('deregisterRewardAsset(address)', (W,)),
                          ('setGenesisRewardShareBps(uint16)', (10_000,)),
                          ('setGenesisTreasury(address)', (safe,)),
                          ('setMaturityDelay(uint64)', (3600,)), ('finalize()', ())):
            self.fail(r, sig, *args, sender=safe, error='Unauthorized(address)')
        self.audit('before the handoff')

    def strangers_rejected(self, stranger):
        r = self.router
        calls = (('onGenesisTransition(uint256,address,address,uint16,uint16)', (1, stranger, stranger, 10000, 10000)),
                 ('accrueGenesisRecovery(uint256)', (10**18,)),
                 ('checkpointGenesisRecovery(uint256,address)', (1, stranger)),
                 ('acceptPendingGenesisRecovery(uint256)', (10**18,)),
                 ('migratePendingGenesisRecovery(address)', (stranger,)),
                 ('setGenesisRewardShareBps(uint16)', (10_000,)), ('setGenesisTreasury(address)', (stranger,)),
                 ('setMaturityDelay(uint64)', (3600,)), ('nominateAuthority(address)', (stranger,)),
                 ('cancelAuthorityTransfer()', ()), ('renounceAuthority()', ()), ('finalize()', ()),
                 ('registerRewardAsset(address)', (stranger,)), ('setRewardAssetEnabled(address,bool)', (W, 'false')),
                 ('deregisterRewardAsset(address)', (W,)), ('recoverSurplus(address,address,uint256)', (W, stranger, 1)))
        for sig, args in calls:
            self.fail(r, sig, *args, sender=stranger, error='Unauthorized(address)')
        self.fail(r, 'diamondCut((address,uint8,bytes4[])[],address,bytes)', '[]', ZERO, '0x', sender=stranger,
                  error='Unauthorized(address)')
        self.fail(r, 'acceptAuthority()', sender=stranger, error='NotPendingAuthority(address)')

    def handoff(self):
        self.begin('Genesis Handoff')
        r, safe, keeper = self.router, B['safe'], self.actor['keeper']
        gas = 0
        steps = ((B['feeReceiver'], 'proposeDistributor(address)', (r,), safe),
                 (r, 'acceptGenesisDistributorRole()', (), keeper),
                 (B['launchDistributor'], 'finalizeLaunchRewards()', (), safe),
                 (B['registry'], 'proposeConsumer(address)', (r,), safe),
                 (r, 'acceptGenesisConsumerRole()', (), keeper))
        for target, sig, args, sender in steps:
            gas += int(self.send(target, sig, *args, sender=sender, label='handoff: ' + sig)['gasUsed'], 16)
        self.note_gas('Genesis Handoff, five calls', gas)
        started = self.now()
        self.check('router holds both roles', address(self.one(B['feeReceiver'], 'activeDistributor()')) == r.lower()
                   and address(self.one(B['registry'], 'activeConsumer()')) == r.lower())
        self.check('tracking starts at the consumer handoff',
                   self.one(r, 'genesisTransferTrackingStartedAt()') == started
                   and self.one(r, 'transferTrackingAvailable()') == 1 and self.one(r, 'genesisRecoveryReady()') == 1)
        self.check('launch rewards finalized', self.one(B['launchDistributor'], 'finalized()') == 1)
        self.check('no pending recovery came across', self.one(r, 'pendingGenesisRecovery()') == 0)
        self.fail(B['feeReceiver'], 'proposeDistributor(address)', B['launchDistributor'], sender=safe,
                  error='DistributorAlreadyActivated(address)')
        self.fail(r, 'acceptGenesisConsumerRole()', sender=keeper, error='UnauthorizedPendingConsumer(address)')
        self.fail(r, 'acceptGenesisDistributorRole()', sender=keeper, error='UnauthorizedPendingDistributor(address)')
        self.call_fails(r, 'acceptPendingGenesisRecovery(uint256)', 10**18, sender=B['launchDistributor'],
                        error='Unauthorized(address)')
        self.call_fails(r, 'onGenesisTransition(uint256,address,address,uint16,uint16)', 1, safe, safe, 10000,
                        10000, sender=B['feeReceiver'], error='Unauthorized(address)')
        self.before_finalize(True)
        self.audit('after the handoff')

    # ------------------------------------------------------------------
    # Registration
    # ------------------------------------------------------------------

    def registration(self):
        self.begin('registration and maturity')
        r, stranger = self.router, self.actor['stranger']
        started = self.one(r, 'genesisTransferTrackingStartedAt()')
        ids = self.ids + self.find_free(6, start=self.ids[0] + 1)
        self.check('eligibility counts from the handoff', self.one(r, 'eligibleAt(uint256)', ids[0])
                   == started + MATURITY)
        self.register(ids[0], error='OperatorNotMature(uint256,uint256)')
        self.warp(MATURITY)
        owner = self.owner_of(ids[0])
        self.register(ids[0], sender=stranger, error='NotOperatorOwner(uint256,address,address)')
        self.send(B['collection'], 'approve(address,uint256)', stranger, ids[0], sender=owner)
        self.register(ids[0], sender=stranger, error='NotOperatorOwner(uint256,address,address)')
        vaulted = self.one(self.probe, 'firstHeldBy(address,address,uint256)', B['collection'], B['vault'], 1)
        self.check('the vault holds an Operator', vaulted != 0)
        self.call_fails(r, 'registerOperator(uint256)', vaulted, sender=B['vault'], error='VaultCannotRegister(uint256)')
        first = self.register(ids[0])
        self.register(ids[0], error='AlreadyRegistered(uint256)')
        for operator in ids[1:4]:
            self.register(operator)
        batch_owner = self.owner_of(ids[4])
        self.fail(r, 'registerOperators(uint256[])', '[]', sender=batch_owner, error='InvalidBatchSize(uint256)')
        self.fail(r, 'registerOperators(uint256[])', '[' + ','.join([str(ids[4])] * 33) + ']', sender=batch_owner,
                  error='InvalidBatchSize(uint256)')
        self.fail(r, 'registerOperators(uint256[])', f'[{ids[4]},{ids[4]}]', sender=batch_owner,
                  error='AlreadyRegistered(uint256)')
        self.fail(r, 'registerOperators(uint256[])', f'[{ids[4]},{ids[0]}]', sender=batch_owner,
                  error='NotOperatorOwner(uint256,address,address)')
        self.send(r, 'registerOperators(uint256[])', f'[{ids[4]}]', sender=batch_owner)
        weight = sum(self.one(B['registry'], 'multiplierBps(uint256)', i) for i in ids[:5])
        self.check('Total Weight is the registered multipliers', self.one(r, 'totalEffectiveWeight()') == weight)
        self.note_gas('first registration, nothing to collect', int(first['gasUsed'], 16))
        self.audit('registration')
        self.late = ids[5]

    # ------------------------------------------------------------------
    # Deposits and claims
    # ------------------------------------------------------------------

    def deposits_and_claims(self):
        self.begin('deposits, claims and receivers')
        r, ids, stranger = self.router, self.ids, self.actor['stranger']
        self.deposit(W, 5 * 10**18 + 13)
        weight = self.one(r, 'totalEffectiveWeight()')
        share = self.pending(ids[0], W)
        expected = (5 * 10**18 + 13) * self.one(B['registry'], 'multiplierBps(uint256)', ids[0]) // weight
        self.check('pending is the weight share of the deposit', abs(share - expected) <= 1)
        self.fail(r, 'addRewards(address,uint256)', W, 0, error='ZeroAmount()')
        self.fail(r, 'addRewards(address,uint256)', stranger, 1, error='RewardAssetNotRegistered(address)')
        self.fail(r, None, value=1, error='NativeAssetUnsupported()', label='native value')
        self.fail(r, None, raw='0xdeadbeef', error='FunctionNotFound(bytes4)', label='unknown selector')
        owner = self.owner_of(ids[0])
        for receiver in (ZERO, r):
            self.fail(r, 'claimOperatorRewards(uint256,address,address)', ids[0], W, receiver, sender=owner,
                      error='InvalidReceiver(address)')
        self.fail(r, 'claimOperatorRewards(uint256,address,address)', ids[0], W, stranger, sender=stranger,
                  error='NotOperatorOwner(uint256,address,address)')
        self.claim(ids[0], W, receiver=self.actor['friend'])
        self.fail(r, 'claimOperatorRewards(uint256,address,address)', ids[0], W, owner, sender=owner,
                  error='NoRewards()')
        self.view(r, 'pendingOperatorRewardsAll(uint256)', ids[1])
        owner = self.owner_of(ids[1])
        due = self.pending(ids[1], W)
        before = self.balance(W, owner)
        self.send(r, 'claimOperatorRewardsBatch(uint256[],address[],address)', f'[{ids[1]},{ids[1]}]', f'[{W},{W},{S}]',
                  owner, sender=owner)
        self.check('a batch with repeated entries pays once', self.balance(W, owner) - before == due)
        self.fail(r, 'claimOperatorRewardsBatch(uint256[],address[],address)', f'[{ids[1]},{ids[2]}]', f'[{W}]', owner,
                  sender=owner, error='NotOperatorOwner(uint256,address,address)')
        self.fail(r, 'syncOperators(uint256[])', '[' + ','.join([str(ids[0])] * 33) + ']',
                  error='InvalidBatchSize(uint256)')
        self.fail(r, 'redistributeHeldForfeiture(address)', W, error='NoHeldForfeiture(address)')
        self.audit('deposits and claims')

    # ------------------------------------------------------------------
    # Transfers, late purchases, vault returns and activation
    # ------------------------------------------------------------------

    def transfers(self):
        self.begin('transfers, late purchases, vault returns and activation')
        r, ids = self.router, self.ids
        buyer, friend, stranger = self.actor['buyer'], self.actor['friend'], self.actor['stranger']
        self.deposit(W, 3 * 10**18)
        # A sale: the seller's unclaimed rewards go to the other registrants.
        seller = self.owner_of(ids[0])
        earned = self.pending(ids[0], W)
        others = {i: self.pending(i, W) for i in ids[1:5]}
        self.transfer(ids[0], buyer)
        self.check('a sold registration is stale and shows nothing pending',
                   self.status(ids[0]) == 2 and self.pending(ids[0], W) == 0)
        before = self.balance(W, seller)
        self.send(r, 'claimOperatorRewards(uint256,address,address)', ids[0], W, seller, sender=seller,
                  label='seller claims after the sale')
        self.check('claiming a sold registration pays nothing and removes it',
                   self.balance(W, seller) == before and self.status(ids[0]) == 0)
        gained = sum(self.pending(i, W) - others[i] for i in others)
        self.check('the seller\'s rewards go to the other registrants', abs(gained - earned) <= len(others) + 1,
                   gained=gained, earned=earned)
        # The buyer has to wait out maturity, so a purchase just before a deposit earns nothing from it.
        self.register(ids[0], error='OperatorNotMature(uint256,uint256)')
        self.deposit(W, 10**18)
        self.check('an unregistered buyer earns nothing', self.pending(ids[0], W) == 0)
        # Buying a registration that nobody has processed yet: registering processes it first.
        earned = self.pending(ids[1], W)
        self.transfer(ids[1], friend)
        self.warp(MATURITY)
        self.register(ids[0])
        self.register(ids[1])
        self.check('the new owner does not share in the forfeiture it triggered', self.pending(ids[1], W) == 0
                   and earned > 0)
        # A round trip back to the same owner is caught by the nonce alone.
        owner = self.owner_of(ids[2])
        self.transfer(ids[2], stranger)
        self.transfer(ids[2], owner)
        self.check('a round trip leaves the owner unchanged but the registration stale',
                   self.owner_of(ids[2]) == owner.lower() and self.status(ids[2]) == 2)
        self.send(r, 'syncOperators(uint256[])', f'[{ids[2]},{ids[3]},{ids[2]}]', sender=self.actor['keeper'])
        output = words(self.records[-1]['trace']['output'])
        results = array(output, output[0])
        self.check('a batch sync forfeits the round trip once', results == [3, 1, 0], results=results)
        # An NFT approval confers no claim.
        owner = self.owner_of(ids[3])
        self.send(B['collection'], 'approve(address,uint256)', stranger, ids[3], sender=owner)
        self.fail(r, 'claimOperatorRewards(uint256,address,address)', ids[3], W, stranger, sender=stranger,
                  error='NotOperatorOwner(uint256,address,address)')
        self.audit('sales and round trips')
        self.vault_round_trip(ids[2])
        self.activation()
        self.audit('transfers')

    def vault_round_trip(self, operator):
        vault, keeper = B['vault'], self.actor['keeper']
        owner = self.owner_of(operator)
        self.check('no vault credit on the Operator', self.one(vault, 'creditActive(uint256)', operator) == 0)
        backing = self.one(vault, 'tokenBacking()')
        price = self.one(vault, 'vaultPrice()')
        before = self.balance(S, keeper)
        self.send(B['collection'], 'approve(address,uint256)', vault, operator, sender=owner)
        self.send(vault, 'redeemGenesis(uint256,address)', operator, keeper, sender=owner, label='vault redemption')
        self.check('redemption pays the real backing', self.balance(S, keeper) == before + price
                   and self.one(vault, 'tokenBacking()') == backing - price)
        self.check('the vault holds the redeemed Operator', self.owner_of(operator) == vault.lower())
        self.sync(operator, expect=0)
        self.call_fails(self.router, 'registerOperator(uint256)', operator, sender=vault,
                        error='VaultCannotRegister(uint256)')
        self.approve(S, keeper, vault)
        required = (0 if self.one(vault, 'epochActive()') else self.one(vault, 'reserveBuyIn()')) \
            + self.one(vault, 'nativeAcquisitionFee()')
        self.send(vault, 'buyGenesis(uint256,address)', operator, keeper, sender=keeper, value=required,
                  label='vault purchase')
        self.check('backing restored by the purchase', self.one(vault, 'tokenBacking()') == backing)
        self.register(operator, error='OperatorNotMature(uint256,uint256)')
        self.warp(MATURITY)
        self.register(operator)
        self.audit('vault round trip')

    def activation(self):
        """An activation right before a fee collection: the upgrade collects first, at the old weight."""
        r = self.router
        operator = next((i for i in self.ids[:5] if self.status(i) == 1
                         and self.one(B['registry'], 'tierOf(uint256)', i) < 4), None)
        self.check('an upgradable registration exists', operator is not None)
        owner = self.owner_of(operator)
        tier = self.one(B['registry'], 'tierOf(uint256)', operator)
        cost = self.one(B['registry'], 'tierCost(uint8)', tier + 1)
        self.buy_statics(owner, cost)
        self.approve(S, owner, B['registry'])
        nonce = self.view(r, 'genesisTransferState(uint256)', operator)[0]
        old = self.view(r, 'registrationOf(uint256)', operator)[2]
        self.generate_fees(10 * 10**18)
        self.send(B['registry'], 'activate(uint256,uint8)', operator, tier + 1, sender=owner, label='activation')
        self.check('an activation keeps the nonce and the registration valid',
                   self.view(r, 'genesisTransferState(uint256)', operator)[0] == nonce and self.status(operator) == 1)
        weight, before = self.one(r, 'totalEffectiveWeight()'), self.book(W)
        mine = self.pending(operator, W)
        receipt = self.sync(operator, expect=2)
        collected = self.book(W)[4] - before[4]
        self.check('the upgrade collected fees first, at the old weight',
                   abs(self.pending(operator, W) - mine - collected * old // weight) <= 1, collected=collected)
        new = self.one(B['registry'], 'multiplierBps(uint256)', operator)
        self.check('weight follows the live multiplier', self.view(r, 'registrationOf(uint256)', operator)[2] == new
                   and self.one(r, 'totalEffectiveWeight()') == weight - old + new)
        self.note_gas('weight upgrade with a fee collection', int(receipt['gasUsed'], 16))

    # ------------------------------------------------------------------
    # Pool fees
    # ------------------------------------------------------------------

    def pool_fees(self):
        self.begin('pool fees from real swaps')
        r, safe = self.router, B['safe']
        self.generate_fees(20 * 10**18)
        statics, weth = self.harvest()
        self.check('swaps produced fees in both assets', statics > 0 and weth > 0, statics=statics, weth=weth)
        self.check('nothing left to collect', self.harvest('fee collection, nothing new') == (0, 0))
        # A matured Operator registering after fees built up shares none of them.
        self.generate_fees(20 * 10**18)
        registered = [i for i in self.ids if self.status(i) == 1]
        before = {i: self.pending(i, W) for i in registered}
        receipt = self.register(self.late)
        self.note_gas('registration with a fee collection', int(receipt['gasUsed'], 16))
        self.check('earlier fees went to those already registered',
                   sum(self.pending(i, W) for i in registered) > sum(before.values()))
        # Governance: share and Treasury through the timelock, deposits toggled by the proposer.
        self.generate_fees(10 * 10**18)
        self.governed(r, 'setGenesisRewardShareBps(uint16)', 10_000, early=True)
        self.check('share updated', self.one(r, 'genesisRewardShareBps()') == 10_000)
        self.generate_fees(10 * 10**18)
        self.harvest('fee collection at a full share')
        self.governed(r, 'setGenesisRewardShareBps(uint16)', 0)
        self.generate_fees(10 * 10**18)
        self.harvest('fee collection at a zero share')
        self.governed(r, 'setGenesisRewardShareBps(uint16)', 10_001, error='InvalidRewardShare(uint256)')
        self.governed(r, 'setGenesisRewardShareBps(uint16)', 4000)
        payee = self.fresh_account('alternate treasury')
        self.governed(r, 'setGenesisTreasury(address)', payee)
        self.generate_fees(10 * 10**18)
        before = self.balance(W, payee)
        self.harvest('fee collection to a new Treasury')
        self.check('the new Treasury receives its part', self.balance(W, payee) > before)
        for invalid in (ZERO, r):
            self.governed(r, 'setGenesisTreasury(address)', invalid, error='InvalidReceiver(address)')
        self.governed(r, 'setGenesisTreasury(address)', B['treasury'])
        self.send(r, 'setRewardAssetEnabled(address,bool)', W, 'false', sender=safe)
        self.generate_fees(10 * 10**18)
        self.harvest('fee collection while WETH takes no deposits')
        self.send(r, 'setRewardAssetEnabled(address,bool)', W, 'true', sender=safe)
        self.audit('pool fees')

    # ------------------------------------------------------------------
    # Credit default
    # ------------------------------------------------------------------

    def credit_default(self):
        self.begin('real credit default and recovery')
        r, vault, keeper = self.router, B['vault'], self.actor['keeper']
        borrower_id = self.ensure_registered(2)[0]
        borrower = self.owner_of(borrower_id)
        fee = self.one(vault, 'creditOriginationFee()')
        self.send(vault, 'openGenesisCredit(uint256,uint256)', borrower_id, 1000 * 10**18, sender=borrower, value=fee,
                  label='open credit')
        self.check('the Operator is locked under credit', self.one(B['collection'], 'locked(uint256)', borrower_id))
        self.fail(B['collection'], 'transferFrom(address,address,uint256)', borrower, keeper, borrower_id,
                  sender=borrower, error='*', label='transfer a locked Operator')
        self.fail(vault, 'recoverGenesisCredit(uint256)', borrower_id, sender=keeper,
                  error='CreditNotRecoverable(uint256,uint40)')
        self.warp(self.one(vault, 'creditRecoverableAt(uint256)', borrower_id) - self.now() + 1)
        weight, book = self.one(r, 'totalEffectiveWeight()'), self.book(S)
        others = {i: self.pending(i, S) for i in self.ids if self.status(i) == 1 and i != borrower_id}
        self.send(vault, 'recoverGenesisCredit(uint256)', borrower_id, sender=keeper, label='credit recovery')
        accrued = self.book(S)[4] - book[4]
        residual = self.one(vault, 'RECOVERY_RESIDUAL()')
        distributed = residual - residual * self.one(vault, 'recoveryCallerShareBps()') // BPS
        self.check('the recovery is indexed for registered Operators', accrued == distributed,
                   accrued=accrued, distributed=distributed)
        self.check('the vault took the Operator back', self.owner_of(borrower_id) == vault.lower()
                   and self.status(borrower_id) == 2)
        self.sync(borrower_id, expect=3)
        gained = sum(self.pending(i, S) - v for i, v in others.items())
        self.check('the defaulted borrower\'s share goes to the others', gained >= accrued - len(others) - 1)
        self.audit('credit recovery')
        self.check('total weight dropped by the borrower', self.one(r, 'totalEffectiveWeight()') < weight)

    # ------------------------------------------------------------------
    # Hostile tokens, donations, claim-only assets and expiry
    # ------------------------------------------------------------------

    def hostile_tokens(self):
        self.begin('hostile tokens, donations, claim-only assets and expiry')
        r = self.router
        holder = self.ensure_registered(1)[0]
        owner = self.owner_of(holder)
        self.register_asset(self.synthetic(19), error='UnsupportedRewardAssetDecimals(address,uint8)')
        for contract in ('MockFeeToken', 'MockSenderFeeToken'):
            token = self.synthetic(contract=contract)
            self.register_asset(token)
            self.mint(token, 10**22)
            self.approve(token, self.actor['contributor'], r)
            self.send(token, 'setFeeEnabled(bool)', 'true')
            self.fail(r, 'addRewards(address,uint256)', token, 10**18,
                      error='InexactTokenTransfer(address,uint256,uint256,uint256)')
            self.send(token, 'setFeeEnabled(bool)', 'false')
            self.deposit(token, 10**18)
            self.send(token, 'setFeeEnabled(bool)', 'true')
            self.fail(r, 'claimOperatorRewards(uint256,address,address)', holder, token, owner, sender=owner,
                      error='InexactTokenTransfer(address,uint256,uint256,uint256)')
            self.send(token, 'setFeeEnabled(bool)', 'false')
            self.claim(holder, token)
        false = self.synthetic(contract='RehearsalFalseToken')
        self.register_asset(false)
        self.mint(false, 10**22)
        self.approve(false, self.actor['contributor'], r)
        self.send(false, 'setFalseReturn(bool)', 'true')
        self.fail(r, 'addRewards(address,uint256)', false, 10**18, error='SafeERC20FailedOperation(address)')
        self.send(false, 'setFalseReturn(bool)', 'false')
        self.deposit(false, 10**18)
        self.send(false, 'setFalseReturn(bool)', 'true')
        self.fail(r, 'claimOperatorRewards(uint256,address,address)', holder, false, owner, sender=owner,
                  error='SafeERC20FailedOperation(address)')
        self.send(false, 'setFalseReturn(bool)', 'false')
        self.claim(holder, false)
        self.reentrancy(holder, owner)
        self.liability_cap(holder)
        self.surplus_and_expiry(holder, owner)
        self.audit('hostile tokens')

    def reentrancy(self, holder, owner):
        """A token that calls back into the router on every transfer, during deposits and claims."""
        r = self.router
        token = self.synthetic()
        self.register_asset(token)
        self.mint(token, 10**22)
        self.approve(token, self.actor['contributor'], r)
        callbacks = (('claimOperatorRewards(uint256,address,address)', (holder, token, owner)),
                     ('addRewards(address,uint256)', (token, 1)), ('harvestGenesisFees()', ()),
                     ('syncOperator(uint256)', (holder,)), ('registerOperator(uint256)', (self.late,)),
                     ('redistributeHeldForfeiture(address)', (token,)),
                     ('claimOperatorRewardsBatch(uint256[],address[],address)', (f'[{holder}]', f'[{token}]', owner)))
        for sig, args in callbacks:
            self.send(token, 'setCallback(address,bytes)', r, self.data(sig, *args))
            self.deposit(token, 10**18)
            self.check('reentry rejected during a deposit: ' + sig, self.one(token, 'callbackAttempted()') == 1
                       and self.one(token, 'callbackSucceeded()') == 0)
            self.send(token, 'setCallback(address,bytes)', r, self.data(sig, *args))
            self.claim(holder, token)
            self.check('reentry rejected during a claim: ' + sig, self.one(token, 'callbackAttempted()') == 1
                       and self.one(token, 'callbackSucceeded()') == 0)
        self.send(token, 'setCallback(address,bytes)', ZERO, '0x')
        self.deposit(token, 10**18)
        self.send(token, 'setBlocked(bool)', 'true')
        self.deposit(W, 10**18)
        self.fail(r, 'claimOperatorRewards(uint256,address,address)', holder, token, owner, sender=owner,
                  error='Error(string)')
        self.claim(holder, W)
        self.sync(holder)
        self.send(token, 'setBlocked(bool)', 'false')
        self.blocked = token

    def liability_cap(self, holder):
        token = self.synthetic(0)
        self.register_asset(token)
        self.mint(token, MAX_LIABILITY + 10**6)
        for amount in (1, 7, 13, 5555):
            self.deposit(token, amount)
        self.deposit(token, MAX_LIABILITY - self.book(token)[4])
        self.fail(self.router, 'addRewards(address,uint256)', token, 1,
                  error='RewardLiabilityLimitExceeded(address,uint256,uint256,uint256)')
        self.claim(holder, token)
        self.deposit(token, 1)

    def surplus_and_expiry(self, holder, owner):
        r, safe, keeper = self.router, B['safe'], self.actor['keeper']
        self.send(W, 'transfer(address,uint256)', r, 777, sender=self.actor['contributor'], label='WETH donation')
        surplus = self.one(r, 'availableSurplus(address)', W)
        self.check('a donation is surplus, not liability', surplus >= 777)
        self.governed(r, 'recoverSurplus(address,address,uint256)', W, keeper, surplus + 1,
                      error='InsufficientSurplus(address,uint256,uint256)')
        before = self.balance(W, keeper)
        self.governed(r, 'recoverSurplus(address,address,uint256)', W, keeper, surplus)
        self.check('only surplus left the router', self.balance(W, keeper) - before == surplus
                   and self.one(r, 'availableSurplus(address)', W) == 0)
        token = self.blocked
        self.governed(r, 'deregisterRewardAsset(address)', token, error='RewardAssetNotClaimOnly(address)')
        self.send(r, 'setRewardAssetEnabled(address,bool)', token, 'false', sender=safe)
        self.fail(r, 'addRewards(address,uint256)', token, 1, error='RewardAssetDisabled(address)')
        self.check('claim-only asset keeps paying', self.claim(holder, token) >= 0)
        liability = self.book(token)[4]
        self.governed(r, 'deregisterRewardAsset(address)', token)
        self.check('expiry moves the liability to expired', self.one(r, 'expiredRewards(address)', token) == liability
                   and self.one(r, 'isRewardAssetDeregistered(address)', token) == 1)
        self.register_asset(token, error='RewardAssetPermanentlyDeregistered(address)')
        self.fail(r, 'claimOperatorRewards(uint256,address,address)', holder, token, owner, sender=owner,
                  error='RewardAssetNotRegistered(address)')
        if liability:
            self.governed(r, 'recoverSurplus(address,address,uint256)', token, keeper, liability)

    # ------------------------------------------------------------------
    # Seeded sequence
    # ------------------------------------------------------------------

    def soak(self):
        self.begin('seeded sequence')
        r, rng = self.router, random.Random(self.args.seed)
        pool = [i for i in self.ids if self.owner_of(i) != B['vault'].lower()]
        token = self.synthetic()
        self.register_asset(token)
        self.mint(token, 10**30)
        assets = [W, token]
        holders = [self.actor[k] for k in ('buyer', 'friend', 'stranger')]
        steps = []
        for n in range(self.args.steps):
            action = SOAK_ACTIONS[n % len(SOAK_ACTIONS)] if n < len(SOAK_ACTIONS) else rng.choice(SOAK_ACTIONS)
            operator, asset = rng.choice(pool), rng.choice(assets)
            owner = self.owner_of(operator)
            if action == 'deposit':
                if self.one(r, 'totalEffectiveWeight()'):
                    amount = rng.choice([1, 2, 13, 5555, 10**12 + 17, 10**18])
                    self.deposit(asset, amount)
                else:
                    self.fail(r, 'addRewards(address,uint256)', asset, 1, error='ZeroEffectiveWeight()')
            elif action == 'claim':
                self.soak_claim(operator, asset, owner, rng.choice(holders))
            elif action == 'sale':
                self.transfer(operator, rng.choice([h for h in holders if h.lower() != owner]))
            elif action == 'round trip':
                middle = rng.choice([h for h in holders if h.lower() != owner])
                self.transfer(operator, middle)
                self.transfer(operator, owner)
            elif action == 'sync':
                self.sync(operator)
            elif action == 'register':
                self.soak_register(operator, owner)
            elif action == 'fees':
                self.generate_fees(rng.choice([1, 5, 20]) * 10**18)
                self.harvest()
            elif action == 'time':
                self.warp(rng.randrange(600, 8 * 3600))
            elif action == 'donation':
                amount = rng.randrange(1, 10**6)
                self.send(token, 'transfer(address,uint256)', r, amount, sender=self.actor['contributor'],
                          label='donation')
            elif action == 'unauthorized':
                stranger = self.actor['nominee']
                status = self.status(operator)
                if status == 1:
                    self.fail(r, 'claimOperatorRewards(uint256,address,address)', operator, asset, stranger,
                              sender=stranger, error='NotOperatorOwner(uint256,address,address)')
                elif status == 0:
                    self.fail(r, 'claimOperatorRewards(uint256,address,address)', operator, asset, stranger,
                              sender=stranger, error='NotRegistered(uint256)')
                self.fail(r, 'recoverSurplus(address,address,uint256)', asset, stranger, 1, sender=stranger,
                          error='Unauthorized(address)')
                self.fail(r, 'setGenesisRewardShareBps(uint16)', BPS, sender=stranger, error='Unauthorized(address)')
            elif action == 'batch claim':
                mine = [i for i in pool if self.owner_of(i) == owner and self.status(i) == 1]
                if mine and any(self.pending(i, a) for i in mine for a in assets):
                    self.impersonate(owner)
                    self.send(r, 'claimOperatorRewardsBatch(uint256[],address[],address)',
                              '[' + ','.join(map(str, mine)) + ']', '[' + ','.join(assets) + ']', owner, sender=owner)
                else:
                    self.sync(operator)
            self.audit(f'step {n}')
            steps.append({'step': n, 'action': action, 'operator': operator, 'asset': asset})
            dump(self.run / 'soak-actions.json', steps)
            if n % 20 == 0:
                print(f'  step {n + 1}/{self.args.steps}', flush=True)
        self.check('every action class ran', {s['action'] for s in steps} == set(SOAK_ACTIONS)
                   or self.args.steps < len(SOAK_ACTIONS))

    def soak_claim(self, operator, asset, owner, receiver):
        r, status = self.router, self.status(operator)
        if status == 1 and self.pending(operator, asset):
            return self.claim(operator, asset, receiver=receiver)
        if status == 1:
            self.impersonate(owner)
            return self.fail(r, 'claimOperatorRewards(uint256,address,address)', operator, asset, owner, sender=owner,
                             error='NoRewards()')
        if status == 2:
            # Anyone's claim on a stale registration processes the forfeiture and pays nothing.
            keeper = self.actor['keeper']
            before = self.balance(asset, keeper)
            self.send(r, 'claimOperatorRewards(uint256,address,address)', operator, asset, keeper, sender=keeper,
                      label='claim of a stale registration')
            return self.check('a stale claim pays nothing and removes the registration',
                              self.balance(asset, keeper) == before and self.status(operator) == 0)
        self.impersonate(owner)
        return self.fail(r, 'claimOperatorRewards(uint256,address,address)', operator, asset, owner, sender=owner,
                         error='NotRegistered(uint256)')

    def soak_register(self, operator, owner):
        r = self.router
        if owner == B['vault'].lower():
            return self.sync(operator)
        self.impersonate(owner)
        status = self.status(operator)
        eligible = self.one(r, 'eligibleAt(uint256)', operator)
        if status == 1:
            return self.register(operator, error='AlreadyRegistered(uint256)')
        if eligible > self.now():
            return self.register(operator, error='OperatorNotMature(uint256,uint256)')
        return self.register(operator)

    # ------------------------------------------------------------------
    # Isolated scenarios
    # ------------------------------------------------------------------

    def capacity(self):
        self.begin('64 reward assets and their gas')
        r = self.router
        added = []
        while self.one(r, 'rewardAssetCount()') < 64:
            token = self.synthetic()
            self.register_asset(token)
            self.mint(token, 10**24)
            self.deposit(token, 10**18)
            added.append(token)
        self.register_asset(self.synthetic(), error='RewardAssetLimitReached()')
        fresh = self.find_free(1, start=max(self.ids) + 1)[0]
        self.warp(MATURITY)
        self.generate_fees(10 * 10**18)
        receipt = self.register(fresh)
        self.note_gas('registration at 64 assets, with a fee collection', int(receipt['gasUsed'], 16))
        self.check('registration at 64 assets fits the budget', int(receipt['gasUsed'], 16) < 15_000_000)
        holder = self.ensure_registered(1, exclude=(fresh,))[0]
        for asset in added:
            self.deposit(asset, 10**18)
        self.transfer(holder, self.counterparty(self.owner_of(holder), 'buyer', 'friend'))
        receipt = self.sync(holder, expect=3)
        self.note_gas('forfeiture at 64 assets', int(receipt['gasUsed'], 16))
        self.check('forfeiture at 64 assets fits the budget', int(receipt['gasUsed'], 16) < 15_000_000)
        owner = self.owner_of(fresh)
        assets = self.assets()
        receipt = self.send(r, 'claimOperatorRewardsBatch(uint256[],address[],address)', f'[{fresh}]',
                            '[' + ','.join(assets) + ']', owner, sender=owner)
        self.note_gas('claim of 64 assets', int(receipt['gasUsed'], 16))
        self.audit('64 assets')

    def consumer_away(self):
        self.begin('the consumer role moves away and back')
        r, safe, keeper = self.router, B['safe'], self.actor['keeper']
        valid = self.ensure_registered(2)
        stand_in = self.deploy('RehearsalStandInConsumer')
        self.send(B['registry'], 'proposeConsumer(address)', stand_in, sender=safe)
        self.send(stand_in, 'accept(address)', B['registry'], sender=keeper)
        self.check('tracking unavailable once the role moves', self.one(r, 'transferTrackingAvailable()') == 0
                   and self.one(r, 'eligibleAt(uint256)', self.ids[0]) == 0)
        waiting = self.find_free(1, start=max(self.ids) + 1)[0]
        self.warp(MATURITY)
        self.register(waiting, error='TransferTrackingUnavailable()')
        holder = valid[0]
        self.deposit(W, 10**18)
        self.claim(holder, W)
        self.generate_fees(5 * 10**18)
        self.harvest('fee collection while the consumer role is away')
        base = next((i for i in valid if self.view(r, 'registrationOf(uint256)', i)[2] == 10_000), None)
        if base is not None:
            owner = self.owner_of(base)
            self.transfer(base, self.counterparty(owner, 'friend', 'stranger'))
            self.transfer(base, owner)
            self.check('documented limit: an unseen base-weight round trip stays valid', self.status(base) == 1)
        sold = valid[-1] if valid[-1] != base else valid[0]
        self.transfer(sold, self.counterparty(self.owner_of(sold), 'buyer', 'friend'))
        self.check('a sale is still caught by the owner check', self.status(sold) == 2)
        self.sync(sold, expect=3)
        self.check('the stand-in consumer saw the transfers', self.one(stand_in, 'transitions()') >= 1)
        self.send(B['registry'], 'proposeConsumer(address)', r, sender=safe)
        self.send(r, 'acceptGenesisConsumerRole()', sender=keeper)
        returned = self.now()
        self.check('tracking restarts', self.one(r, 'genesisTransferTrackingStartedAt()') == returned)
        self.register(waiting, error='OperatorNotMature(uint256,uint256)')
        self.check('every Operator matures again', self.one(r, 'eligibleAt(uint256)', waiting) == returned + MATURITY)
        self.warp(MATURITY)
        self.register(waiting)
        self.audit('consumer role back')

    def zero_weight_with_held_statics(self):
        """Processes every registration, so all remaining value is held at zero weight."""
        r = self.router
        self.ensure_registered(1)
        self.generate_fees(5 * 10**18)
        self.harvest('fee collection before every registration goes')
        registered = self.registered_ids()
        for operator in registered:
            if self.status(operator) == 1:
                self.transfer(operator, self.counterparty(self.owner_of(operator), 'buyer', 'friend'))
            self.sync(operator, expect=3)
        self.check('no weight remains', self.one(r, 'totalEffectiveWeight()') == 0)
        held = self.book(S)[5]
        self.check('STATICS is held while no Operator is registered', held > 0
                   and self.one(r, 'pendingGenesisRecovery()') == held)
        return held

    def registered_ids(self):
        ws = []
        for operator in sorted(set(self.ids)):
            if address(self.view(self.router, 'registrationOf(uint256)', operator)[0]) != ZERO:
                ws.append(operator)
        return ws

    def distributor_away_registered(self):
        self.begin('the distributor role moves away while Operators are registered')
        r, safe, keeper = self.router, B['safe'], self.actor['keeper']
        held = self.zero_weight_with_held_statics()
        self.warp(MATURITY)
        newcomer = next(i for i in self.ids if self.status(i) == 0 and self.owner_of(i) != B['vault'].lower()
                        and self.one(r, 'eligibleAt(uint256)', i) <= self.now())
        self.register(newcomer)
        self.check('registration does not release held value', self.book(S)[5] == held
                   and self.one(r, 'pendingGenesisRecovery()') == 0)
        successor = self.deploy('RehearsalSuccessorDistributor', 'constructor(address,address)', B['vault'], S)
        self.send(B['feeReceiver'], 'proposeDistributor(address)', successor, sender=safe)
        self.send(successor, 'accept(address)', B['feeReceiver'], sender=keeper, label='successor accepts')
        self.check('nothing migrates while Operators are registered', self.one(successor, 'received()') == 0
                   and self.balance(S, successor) == 0)
        self.check('held STATICS released to the registered Operator', self.book(S)[5] == 0
                   and abs(self.pending(newcomer, S) - held) <= 1)
        self.check('router no longer the distributor', self.one(r, 'genesisRecoveryReady()') == 0)
        self.fail(B['feeReceiver'], 'proposeDistributor(address)', r, sender=safe,
                  error='DistributorAlreadyActivated(address)')
        self.impersonate(successor)
        self.fail(r, 'acceptPendingGenesisRecovery(uint256)', 1, sender=successor, error='Unauthorized(address)')
        self.harvest('fees attributed before the handoff')
        self.check('nothing more to collect once the role moved', self.harvest('fee collection, role gone')
                   == (0, 0))
        self.check('WETH is still held', self.book(W)[5] > 0)
        self.send(r, 'redistributeHeldForfeiture(address)', W, sender=self.actor['keeper'])
        self.check('held WETH released to the registered Operator', self.book(W)[5] == 0
                   and self.pending(newcomer, W) > 0)
        self.claim(newcomer, S)
        self.audit('distributor away, registered')

    def distributor_away_to_router(self):
        self.begin('the distributor role moves to a second router at zero weight')
        r, safe, keeper = self.router, B['safe'], self.actor['keeper']
        held = self.zero_weight_with_held_statics()
        second = self.deploy_router()
        self.router = second
        self.register_asset(S)
        self.register_asset(W)
        self.router = r
        self.send(B['feeReceiver'], 'proposeDistributor(address)', second, sender=safe)
        self.send(second, 'acceptGenesisDistributorRole()', sender=keeper, label='second router accepts')
        self.check('held STATICS migrated out under the live fee receiver', self.book(S)[5] == 0
                   and self.one(r, 'pendingGenesisRecovery()') == 0)
        self.check('the second router took it as pending recovery', self.book(S, second)[5] == held
                   and self.one(second, 'pendingGenesisRecovery()') == held and self.balance(S, second) >= held)
        self.check('roles follow the handoff', self.one(r, 'genesisRecoveryReady()') == 0
                   and self.one(second, 'genesisRecoveryReady()') == 1)
        self.audit('first router after migrating out')
        self.audit('second router after migrating in', router=second)

    def deploy_router(self):
        """A second release router, built from the same artifacts and initializer as the deployment script's."""
        facets = {name: self.deploy(name) for name in FACETS}
        init = self.deploy('OperatorFeeRouterInit')
        cuts = '[' + ','.join(f"({facets[n]},0,[{','.join(self.candidate['facets'][n]['selectors'])}])"
                              for n in FACETS) + ']'
        calldata = self.data('initialize((address,address,address,uint16))',
                             f"({B['collection']},{B['feeReceiver']},{B['treasury']},4000)")
        diamond = self.deploy('OperatorFeeRouterDiamond', 'constructor(address,(address,uint8,bytes4[])[],address,bytes)',
                              B['timelock'], cuts, init, calldata)
        self.routers.append(diamond)
        self.release_routers.append(diamond)
        return diamond

    def cuts(self):
        self.begin('cuts and the upgrade check')
        r, safe = self.router, B['safe']
        cut = 'diamondCut((address,uint8,bytes4[])[],address,bytes)'
        self.fail(r, cut, '[]', ZERO, '0x', sender=safe, error='Unauthorized(address)')
        required = [selector(s) for s in (cut, 'finalize()', 'facets()', 'supportsInterface(bytes4)')]
        for sel in required:
            self.governed(r, cut, f'[({ZERO},2,[{sel}])]', ZERO, '0x', error='SelectorRequired(bytes4)')
        loupe = self.candidate['facets']['DiamondLoupeFacet']['address']
        operator_facet = self.candidate['facets']['OperatorFacet']['address']
        ping = selector('rehearsalPing()')
        self.governed(r, cut, f'[({r},0,[{ping}])]', ZERO, '0x', error='DiamondCannotBeFacet()')
        self.governed(r, cut, f'[({loupe},2,[{selector("syncOperator(uint256)")}])]', ZERO, '0x',
                      error='RemoveFacetMustBeZero(address)')
        self.governed(r, cut, f'[({operator_facet},1,[{selector("syncOperator(uint256)")}])]', ZERO, '0x',
                      error='SelectorUnchanged(bytes4)')
        self.governed(r, cut, f'[({loupe},0,[{selector("syncOperator(uint256)")}])]', ZERO, '0x',
                      error='SelectorAlreadyExists(bytes4)')
        self.governed(r, cut, f'[({loupe},0,[])]', ZERO, '0x', error='EmptySelectors()')
        init = self.candidate['init']
        again = self.data('initialize((address,address,address,uint16))',
                          f"({B['collection']},{B['feeReceiver']},{B['treasury']},4000)")
        self.governed(r, cut, '[]', init, again, error='InitializationFailed(bytes)')
        extra = self.deploy('RehearsalExtraFacet')
        self.governed(r, cut, f'[({extra},0,[{ping}])]', ZERO, '0x', early=True)
        self.check('an added facet routes', address(self.one(r, 'facetAddress(bytes4)', ping)) == extra.lower())
        self.view(r, 'rehearsalPing()')
        self.before_finalize(False, 'is not a release facet')
        self.governed(r, cut, f'[({ZERO},2,[{ping}])]', ZERO, '0x')
        self.before_finalize(True)
        reviewed = upgrade.post_cut_check(self, upgrade.apply_cut(self, upgrade.load_cut(
            {'cuts': [{'artifact': 'OperatorFacet', 'action': 'replace', 'selectors': 'artifact'}]}, self)),
            mode='pass')
        self.check('the upgrade check passes a reviewed facet copy', reviewed['passed'], report=reviewed)
        self.before_finalize(True)
        with self.isolated('a cut that breaks the transfer callback'):
            broken = upgrade.post_cut_check(self, upgrade.apply_cut(self, upgrade.load_cut(
                {'cuts': [{'artifact': 'RehearsalBrokenTransitionFacet', 'action': 'replace',
                           'selectors': ['onGenesisTransition(uint256,address,address,uint16,uint16)']}]}, self)),
                mode='transfer-fails')
            self.check('the upgrade check fails a cut that blocks transfers',
                       not broken['passed'] and broken['failedStep'] == 'Operator transfer', report=broken)
        self.audit('cuts')

    def authority(self):
        self.begin('authority handover, finalization and renouncing')
        r, safe, nominee, stranger = self.router, B['safe'], self.actor['nominee'], self.actor['stranger']
        holder = self.ensure_registered(1)[0]
        self.governed(r, 'cancelAuthorityTransfer()', error='NoPendingAuthority()')
        for invalid in (ZERO, r):
            self.governed(r, 'nominateAuthority(address)', invalid, error='InvalidAuthority(address)')
        self.governed(r, 'nominateAuthority(address)', nominee)
        self.fail(r, 'acceptAuthority()', sender=stranger, error='NotPendingAuthority(address)')
        self.governed(r, 'cancelAuthorityTransfer()')
        self.fail(r, 'acceptAuthority()', sender=nominee, error='NotPendingAuthority(address)')
        self.governed(r, 'nominateAuthority(address)', nominee)
        self.send(r, 'acceptAuthority()', sender=nominee)
        self.check('authority moved', address(self.one(r, 'authority()')) == nominee.lower()
                   and self.one(r, 'pendingAuthority()') == 0)
        token = self.synthetic()
        self.register_asset(token, sender=safe, error='Unauthorized(address)')
        self.register_asset(token, sender=nominee)
        self.fail(r, 'setMaturityDelay(uint64)', 59 * 60, sender=nominee, error='InvalidMaturityDelay(uint64)')
        self.fail(r, 'setMaturityDelay(uint64)', 15 * 86400, sender=nominee, error='InvalidMaturityDelay(uint64)')
        self.send(r, 'setMaturityDelay(uint64)', 3600, sender=nominee)
        self.fail(r, 'renounceAuthority()', sender=nominee, error='NotFinalized()')
        self.send(r, 'nominateAuthority(address)', B['timelock'], sender=nominee)
        self.governed(r, 'acceptAuthority()')
        self.check('authority back with the timelock', address(self.one(r, 'authority()')) == B['timelock'].lower())
        cut = 'diamondCut((address,uint8,bytes4[])[],address,bytes)'
        caller = self.deploy('RehearsalCutCallerFacet')
        rehearsal_cut = selector('rehearsalCut((address,uint8,bytes4[])[])')
        self.governed(r, cut, f'[({caller},0,[{rehearsal_cut}])]', ZERO, '0x')
        extra = self.deploy('RehearsalExtraFacet')
        ping = selector('rehearsalPing()')
        self.send(r, 'rehearsalCut((address,uint8,bytes4[])[])', f'[({extra},0,[{ping}])]', sender=stranger,
                  label='documented trust: a hostile facet cuts before finalization')
        self.before_finalize(False, 'is not a release facet')
        self.governed(r, 'finalize()')
        self.check('finalized', self.one(r, 'finalized()') == 1)
        self.fail(r, 'rehearsalCut((address,uint8,bytes4[])[])', f'[({ZERO},2,[{ping}])]', sender=stranger,
                  error='CutsDisabled()')
        self.governed(r, cut, f'[({ZERO},2,[{ping}])]', ZERO, '0x', error='CutsDisabled()')
        self.governed(r, 'finalize()', error='AlreadyFinalized()')
        self.before_finalize(False, 'finalization state mismatch')
        self.governed(r, 'setGenesisRewardShareBps(uint16)', 5000)
        self.governed(r, 'setMaturityDelay(uint64)', 7200)
        self.governed(r, 'setGenesisTreasury(address)', self.fresh_account('alternate treasury'))
        self.governed(r, 'renounceAuthority()')
        self.check('authority renounced', self.one(r, 'authority()') == 0)
        self.register_asset(self.synthetic(), sender=safe, error='Unauthorized(address)')
        self.governed(r, 'setMaturityDelay(uint64)', 3600, error='Unauthorized(address)')
        self.deposit(W, 10**18)
        self.claim(holder, W)
        self.generate_fees(5 * 10**18)
        self.harvest('fee collection after renouncing')
        self.audit('after renouncing')

    # ------------------------------------------------------------------
    # Coverage
    # ------------------------------------------------------------------

    def coverage(self):
        self.begin('selector coverage')
        routers = {r.lower() for r in self.release_routers}
        names = {}
        for name in FACETS:
            for signature, sel in self.artifact(name)['methodIdentifiers'].items():
                names['0x' + sel] = f'{name}.{signature}'
        installed = set()
        for facet in self.addresses(self.router, 'facetAddresses()'):
            ws = self.view(self.router, 'facetFunctionSelectors(address)', facet)
            installed |= {'0x' + f'{w:064x}'[:8] for w in array(ws, ws[0])}
        self.check('installed selectors are the release set', installed == set(names))
        rows = {sel: {'function': names[sel], 'successfulTransactions': [], 'revertedTransactions': [],
                      'committedCalls': [], 'reads': 0} for sel in sorted(installed)}

        def committed(trace, path=()):
            if trace.get('error'):
                return
            yield trace, path
            for n, child in enumerate(trace.get('calls', [])):
                yield from committed(child, path + (n,))

        for record in self.records:
            tx = record['transaction']
            ok = int(record['receipt']['status'], 16) == 1
            if (tx.get('to') or '').lower() in routers and tx['input'][:10].lower() in rows:
                rows[tx['input'][:10].lower()]['successfulTransactions' if ok else 'revertedTransactions'].append(
                    record['sequence'])
            if not ok:
                continue
            for call, path in committed(record['trace']):
                if path and (call.get('to') or '').lower() in routers and call.get('type') != 'DELEGATECALL':
                    sel = (call.get('input') or '')[:10].lower()
                    if sel in rows:
                        rows[sel]['committedCalls'].append({'transaction': record['sequence'], 'callPath': list(path)})
        for line in (self.run / 'reads.jsonl').read_text().splitlines():
            read = json.loads(line)
            if read['to'].lower() in routers and read['input'][:10].lower() in rows:
                rows[read['input'][:10].lower()]['reads'] += 1
        dump(self.run / 'selector-coverage.json', rows)
        missing = [row['function'] for row in rows.values()
                   if not (row['successfulTransactions'] or row['committedCalls'] or row['reads'])]
        self.check('every installed selector was exercised', not missing, missing=missing)
