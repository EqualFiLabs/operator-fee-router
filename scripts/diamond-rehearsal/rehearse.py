#!/usr/bin/env python3
"""Adversarial Robinhood fork rehearsal of the Router Diamond.

The release is deployed with the real deployment script and recorded with the real finalizer on an Anvil fork that
this run starts and owns. The run then performs the Genesis Handoff and attacks the router with mined transactions.
Python orchestrates and cast sends every transaction. Nothing is broadcast upstream, and no deployed contract's code
or storage is replaced.

    rehearse.py run [--port N] [--block N] [--seed N] [--steps N]
    rehearse.py upgrade CUT_JSON [--manifest FINAL_RECORD] [--port N] [--block N]
    rehearse.py stop RUN_DIRECTORY

Load ROBINHOOD_MAINNET from the private RPC configuration in the same shell first. RPC values never reach the output
or the evidence.
"""

import argparse
import contextlib
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import subprocess
import sys
import time
import urllib.request
from urllib.parse import urlparse

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
RESULTS = ROOT / '.rehearsal-results'

CHAIN_ID = 4663
COLLECTION_SIZE = 5_555
RAY = 10**27
BPS = 10_000
MAX_LIABILITY = 2**96 - 1
DELAY = 86_400
MATURITY = 6 * 3600
ZERO = '0x' + '00' * 20
Z32 = '0x' + '00' * 32
MARKER = '0x00000000000000000000000000000000feed4664'
GAS_LIMIT = 60_000_000

B = {
    'collection': '0xad5E9F96A91D1A6F550580b157af2068A0e8F0BE',
    'registry': '0xfC62e99CaE93878f83801f3d6Bb4f1762E720B30',
    'vault': '0x8AAAF9a22f439589987B8f1e69d79ca4f648C297',
    'feeReceiver': '0x4aa7237527A120c5aFD8Eb89718b57DaB3EDb6cc',
    'launchDistributor': '0xB6583f04e8C606e9F07E39e754Aba77B250Dc3FD',
    'statics': '0x2d8d6F4A93AcD7a916A5a654ec8b690bA3B3EAdd',
    'weth': '0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73',
    'treasury': '0x0Ce4140f3Ab03024623a75F248D467912C7E1725',
    'safe': '0x603A8A2f22ac1d61E9c932A4F6Fa23170CEcb9Ff',
    'timelock': '0x94829084Fca41ECE4648D328caEfc813a4Bc8A5b',
    'universalRouter': '0x8876789976dEcBfCbBbe364623C63652db8C0904',
    'permit2': '0x000000000022D473030F116dDEE9F6B43aC78BA3',
    'poolHooks': '0x4e3468951D49f2EEa976eD0D6e75fFCb44a9a544',
}
POOL_FEE = 15_000
POOL_TICK_SPACING = 100
# Deployed contracts that must have code at the anchor and never send a rehearsal transaction.
DEPLOYED = ('collection', 'registry', 'vault', 'feeReceiver', 'launchDistributor', 'statics', 'weth', 'timelock',
            'universalRouter', 'permit2', 'poolHooks')
NEVER_SENDERS = {B[name].lower() for name in DEPLOYED} | {B['treasury'].lower()}
FACETS = ('DiamondCutFacet', 'DiamondLoupeFacet', 'GovernanceFacet', 'RewardAssetFacet', 'RewardDepositFacet',
          'OperatorFacet', 'RouterViewFacet', 'GenesisFacet')
RELEASE = ('OperatorFeeRouterDiamond', 'OperatorFeeRouterInit', *FACETS)
SYNTHETIC_TOKENS = ('RehearsalToken', 'RehearsalFalseToken', 'MockFeeToken', 'MockSenderFeeToken')
CANDIDATE = 'deployments/4663/operator-fee-router-diamond.candidate.json'
FINAL_RECORD = 'deployments/4663/operator-fee-router-diamond.json'
ACTORS = ('deployer', 'contributor', 'trader', 'keeper', 'buyer', 'friend', 'stranger', 'nominee')


class RehearsalFailure(Exception):
    pass


def dump(path, value):
    path = Path(path)
    temporary = path.with_suffix(path.suffix + '.new')
    temporary.write_text(json.dumps(value, indent=2) + '\n')
    temporary.replace(path)


def append(path, value):
    with Path(path).open('a') as handle:
        handle.write(json.dumps(value) + '\n')


def redact(text):
    for name in ('ROBINHOOD_MAINNET', 'ROBINHOOD_TESTNET'):
        secret = os.environ.get(name, '')
        if secret:
            text = text.replace(secret, '[upstream RPC]')
    return re.sub(r'(?:https?|wss?)://[^\s"\'<>]+', '[RPC URL]', text)


def local_url(url):
    """Writes go only to a plain numeric loopback HTTP endpoint."""
    parsed = urlparse(url)
    if (parsed.scheme != 'http' or parsed.hostname != '127.0.0.1' or not parsed.port or parsed.username
            or parsed.password or parsed.path not in ('', '/') or parsed.query or parsed.fragment
            or url != f'http://127.0.0.1:{parsed.port}'):
        raise ValueError('writes require a plain numeric loopback HTTP endpoint')


def rpc_answer(url, method, params):
    payload = json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': method, 'params': params}).encode()
    request = urllib.request.Request(url, payload, {'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(request, timeout=600) as response:
            return json.load(response)
    except Exception as exc:
        raise RehearsalFailure(redact(f'{method} failed: {exc}')) from None


def rpc(url, method, params):
    answer = rpc_answer(url, method, params)
    if 'error' in answer:
        raise RehearsalFailure(redact(f'{method} failed: {json.dumps(answer["error"])[:2000]}'))
    return answer['result']


def tool_env(extra=None):
    """A child environment without the upstream endpoint, so tools can only reach what they are given."""
    secrets = {os.environ.get(name) for name in ('ROBINHOOD_MAINNET', 'ROBINHOOD_TESTNET')} - {None, ''}
    env = {key: value for key, value in os.environ.items()
           if value not in secrets and key not in ('ETH_RPC_URL', 'FOUNDRY_ETH_RPC_URL', 'ROBINHOOD_MAINNET',
                                                   'ROBINHOOD_TESTNET')}
    env.update(extra or {})
    return env


def command(args, env=None, cwd=ROOT, check=True):
    result = subprocess.run([str(arg) for arg in args], cwd=cwd, text=True, capture_output=True,
                            env=env if env is not None else tool_env())
    if check and result.returncode:
        raise RehearsalFailure(redact(f'{Path(str(args[0])).name} failed: {result.stderr[-4000:]}{result.stdout[-2000:]}'))
    return result if not check else result.stdout.strip()


def words(data):
    body = data.removeprefix('0x')
    if len(body) % 64:
        raise ValueError('non-word ABI response')
    return [int(body[i:i + 64], 16) for i in range(0, len(body), 64)]


def address(word):
    return '0x' + f'{word:040x}'


def array(ws, offset):
    """A dynamic array of static words at a byte offset into the return data."""
    start = offset // 32
    return ws[start + 1:start + 1 + ws[start]]


_SIGNATURES = {}


def selector(signature):
    """The 4-byte selector of a function or error signature."""
    if signature not in _SIGNATURES:
        _SIGNATURES[signature] = command(['cast', 'sig', signature])
    return _SIGNATURES[signature]


def topic(signature):
    """The topic of an event signature."""
    key = 'event ' + signature
    if key not in _SIGNATURES:
        _SIGNATURES[key] = command(['cast', 'keccak', signature])
    return _SIGNATURES[key]


def runtime_matches(artifact, deployed):
    """Runtime equality, ignoring only the artifact's declared immutable spans."""
    template = bytearray.fromhex(artifact['deployedBytecode']['object'].removeprefix('0x'))
    actual = bytes.fromhex(deployed.removeprefix('0x'))
    if len(template) != len(actual):
        return False
    for spans in artifact['deployedBytecode'].get('immutableReferences', {}).values():
        for span in spans:
            template[span['start']:span['start'] + span['length']] = actual[span['start']:span['start'] + span['length']]
    return bytes(template) == actual


def serve(args):
    """Detached supervisor: keeps the fork alive after a client disconnect and redacts all of Anvil's output."""
    os.umask(0o077)
    run = Path(args.directory)
    argv = ['anvil', '--fork-url', os.environ['ROBINHOOD_MAINNET'], '--fork-block-number', str(args.block),
            '--chain-id', str(CHAIN_ID), '--host', '127.0.0.1', '--port', str(args.port), '--steps-tracing',
            '--no-rate-limit', '--silent']
    with (run / 'anvil.log').open('a') as log:
        child = subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        dump(run / 'service.json', {'supervisorPid': os.getpid(), 'anvilPid': child.pid, 'port': args.port,
                                    'block': args.block, 'token': args.token})

        def finish(*_):
            child.terminate()

        signal.signal(signal.SIGTERM, finish)
        signal.signal(signal.SIGINT, finish)
        for line in child.stdout:
            log.write(redact(line))
            log.flush()
        child.wait()


def stop(args):
    run = Path(args.directory).resolve()
    service = json.loads((run / 'service.json').read_text())
    pid = service['supervisorPid']
    try:
        cmdline = Path(f'/proc/{pid}/cmdline').read_bytes().split(b'\0')
    except OSError:
        print('The run\'s fork is not running')
        return
    if b'serve' not in cmdline or str(run).encode() not in cmdline or str(service['token']).encode() not in cmdline:
        raise RehearsalFailure('service ownership verification failed')
    os.kill(pid, signal.SIGTERM)
    for _ in range(100):
        with socket.socket() as sock:
            if sock.connect_ex(('127.0.0.1', service['port'])) != 0:
                print('Owned fork stopped')
                return
        time.sleep(.1)
    raise RehearsalFailure('owned service has not stopped yet')


class Campaign:
    """One rehearsal run: its fork, its evidence and every guarded write."""

    def __init__(self, args, kind='run'):
        os.umask(0o077)
        self.args = args
        RESULTS.mkdir(exist_ok=True)
        stamp = time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())
        self.run = RESULTS / f'diamond-{kind}-{stamp}-{os.urandom(3).hex()}'
        self.run.mkdir()
        self.kind = kind
        self.url = f'http://127.0.0.1:{args.port}'
        local_url(self.url)
        self.records, self.checks = [], []
        self.reads = self.observed_failures = 0
        self.phase, self.branch = 'preflight', 'main'
        self.cache, self.deployments, self.gas = {}, {}, {}
        self.index_floor = {}
        self.router = None
        self.routers = []
        # Every release Diamond this run deployed, on any branch; snapshots do not remove them.
        self.release_routers = []
        self.source = self.run / 'source'
        self.out = self.run / 'out'
        self.build_env = tool_env({'FOUNDRY_OUT': str(self.out), 'FOUNDRY_CACHE_PATH': str(self.run / 'cache')})
        print(f'Private evidence: {self.run}', flush=True)

    # ------------------------------------------------------------------
    # Evidence
    # ------------------------------------------------------------------

    def check(self, label, condition, **data):
        record = {'phase': self.phase, 'branch': self.branch, 'check': label, 'passed': bool(condition), **data}
        self.checks.append(record)
        append(self.run / 'checks.jsonl', record)
        if not condition:
            raise AssertionError(f'{label}: {json.dumps(data, default=str)[:2000]}')

    def begin(self, name):
        self.phase = name
        print(f'[{name}] {len(self.records)} transactions, {len(self.checks)} checks', flush=True)

    def note_gas(self, label, used):
        self.gas.setdefault(label, []).append(used)
        dump(self.run / 'gas.json', self.gas)

    # ------------------------------------------------------------------
    # Fork ownership and guarded writes
    # ------------------------------------------------------------------

    def guard(self):
        local_url(self.url)
        if 'anvil' not in rpc(self.url, 'web3_clientVersion', []).lower():
            raise RehearsalFailure('local client is not Anvil')
        if int(rpc(self.url, 'eth_chainId', []), 16) != CHAIN_ID:
            raise RehearsalFailure('local chain ID guard failed')
        block = rpc(self.url, 'eth_getBlockByNumber', [hex(self.block), False])
        if not block or block['hash'] != self.anchor['hash']:
            raise RehearsalFailure('fork anchor guard failed')
        if int(rpc(self.url, 'eth_getBalance', [MARKER, 'latest']), 16) != self.token:
            raise RehearsalFailure('run ownership marker failed')

    def mutate(self, method, params):
        self.guard()
        if not method.startswith(('anvil_', 'evm_')):
            raise ValueError('unsupported control mutation')
        if method in ('anvil_setCode', 'anvil_setStorageAt', 'anvil_setNonce', 'anvil_reset'):
            raise ValueError('the rehearsal never replaces code or storage')
        if method == 'anvil_setBalance' and params[0].lower() in NEVER_SENDERS:
            raise ValueError('deployed contracts are never gas-seeded')
        before = rpc(self.url, 'eth_blockNumber', [])
        result = rpc(self.url, method, params)
        append(self.run / 'controls.jsonl', {'phase': self.phase, 'branch': self.branch, 'method': method,
                                             'params': params, 'result': result, 'beforeBlock': before})
        return result

    def impersonate(self, who):
        if who.lower() in NEVER_SENDERS:
            raise RehearsalFailure(f'{who} is a deployed contract and never sends rehearsal transactions')
        self.mutate('anvil_impersonateAccount', [who])
        if int(rpc(self.url, 'eth_getBalance', [who, 'latest']), 16) < 10**21:
            self.mutate('anvil_setBalance', [who, hex(10**23)])

    def fresh_account(self, role):
        """An account derived from this run's secret, checked to have no code at the fork."""
        who = '0x' + hashlib.sha256(f'{self.token}:{role}'.encode()).hexdigest()[-40:]
        self.check('fresh account has no code: ' + role, rpc(self.url, 'eth_getCode', [who, 'latest']) == '0x')
        self.impersonate(who)
        return who

    def warp(self, seconds):
        self.mutate('evm_increaseTime', [seconds])
        self.mutate('evm_mine', [])

    def now(self):
        return int(rpc(self.url, 'eth_getBlockByNumber', ['latest', False])['timestamp'], 16)

    @contextlib.contextmanager
    def isolated(self, name):
        """Runs a scenario on a snapshot and restores it afterwards. A failure leaves the fork as it is."""
        snapshot = self.mutate('evm_snapshot', [])
        saved = (self.branch, dict(self.index_floor), self.router, list(self.routers), self.save_state())
        self.branch = name
        yield
        self.check('snapshot restored', self.mutate('evm_revert', [snapshot]) is True, branch=name)
        self.branch, self.index_floor, self.router, self.routers, state = saved
        self.restore_state(state)

    def save_state(self):
        return None

    def restore_state(self, state):
        pass

    # ------------------------------------------------------------------
    # Reads
    # ------------------------------------------------------------------

    def data(self, sig, *args):
        key = (sig, tuple(str(arg) for arg in args))
        if key not in self.cache:
            self.cache[key] = command(['cast', 'calldata', sig, *map(str, args)])
        return self.cache[key]

    def raw_view(self, target, data, sender=None):
        block = rpc(self.url, 'eth_blockNumber', [])
        call = {'to': target, 'data': data}
        if sender:
            call['from'] = sender
        result = rpc(self.url, 'eth_call', [call, block])
        self.reads += 1
        append(self.run / 'reads.jsonl', {'phase': self.phase, 'branch': self.branch, 'to': target, 'from': sender,
                                          'input': data, 'blockNumber': block, 'output': result})
        return result

    def view(self, target, sig, *args):
        return words(self.raw_view(target, self.data(sig, *args)))

    def one(self, target, sig, *args):
        return self.view(target, sig, *args)[0]

    def addresses(self, target, sig, *args):
        ws = self.view(target, sig, *args)
        return [address(w) for w in array(ws, ws[0])]

    def balance(self, asset, who):
        return self.one(asset, 'balanceOf(address)', who)

    def owner_of(self, operator):
        return address(self.one(B['collection'], 'ownerOf(uint256)', operator))

    def book(self, asset, router=None):
        """indexRay, indexRemainder, totalAdded, totalClaimed, liability, held, heldRemainder, registered, enabled."""
        return self.view(router or self.router, 'rewardBook(address)', asset)

    def assets(self, router=None):
        return self.addresses(router or self.router, 'rewardAssets()')

    # ------------------------------------------------------------------
    # Transactions
    # ------------------------------------------------------------------

    def send(self, target, sig=None, *args, sender=None, error=None, value=0, raw=None, label=None, gas=GAS_LIMIT):
        self.guard()
        sender = sender or self.actor['contributor']
        data = raw if raw is not None else (self.data(sig, *args) if sig else '0x')
        label = label or sig or 'deployment'
        context = self.fee_context() if self.router and not error else None
        argv = ['cast', 'send', '--rpc-url', self.url, '--unlocked', '--from', sender, '--gas-limit', str(gas),
                '--async', '--value', str(value)]
        argv += [target, data] if target else ['--create', data]
        tx = command(argv)
        if not re.fullmatch('0x[0-9a-fA-F]{64}', tx):
            raise RehearsalFailure('cast did not return one transaction hash')
        record = self.capture(tx, label, error)
        receipt = record['receipt']
        self.check('mined payload is the one sent', record['transaction']['input'].lower() == data.lower()
                   and record['transaction']['from'].lower() == sender.lower()
                   and (not target or (record['transaction']['to'] or '').lower() == target.lower()), transaction=label)
        self.check_outcome(record, error)
        if context is not None:
            self.check_fee_events(receipt, context, target)
        return receipt

    def capture(self, tx, label, error):
        receipt = None
        for _ in range(600):
            receipt = rpc(self.url, 'eth_getTransactionReceipt', [tx])
            if receipt:
                break
            time.sleep(.1)
        if not receipt:
            raise RehearsalFailure('transaction receipt deadline exceeded')
        transaction = rpc(self.url, 'eth_getTransactionByHash', [tx])
        trace = rpc(self.url, 'debug_traceTransaction', [tx, {'tracer': 'callTracer'}])
        record = {'sequence': len(self.records) + 1, 'phase': self.phase, 'branch': self.branch, 'label': label,
                  'expectedError': error, 'receipt': receipt, 'transaction': transaction, 'trace': trace}
        dump(self.run / f'tx-{record["sequence"]:05d}.json', record)
        self.records.append(record)
        return record

    def check_outcome(self, record, error):
        receipt, label = record['receipt'], record['label']
        self.check('receipt status: ' + label, int(receipt['status'], 16) == (0 if error else 1),
                   tx=receipt['transactionHash'], status=receipt['status'])
        if error == '*':
            self.check('reverted in the root call', bool(record['trace'].get('error')),
                       output=record['trace'].get('output', '0x')[:202])
        elif error:
            expected = selector(error)
            output = record['trace'].get('output', '0x')
            self.check('exact revert selector: ' + error, output.startswith(expected), expected=expected,
                       output=output[:202])

    def adopt(self, tx, label):
        """Records a transaction another tool sent to this fork, such as the deployment script's."""
        self.guard()
        record = self.capture(tx, label, None)
        self.check_outcome(record, None)
        return record

    def snapshot_financial(self):
        """Books, balances and weight that no failed transaction may change."""
        if not self.router:
            return None
        assets = sorted(set(self.assets()) | {B['statics'].lower(), B['weth'].lower()})
        state = {'total': self.one(self.router, 'totalEffectiveWeight()'),
                 'treasury': [self.balance(a, B['treasury']) for a in (B['statics'], B['weth'])]}
        for asset in assets:
            state[asset] = (self.book(asset) if self.one(self.router, 'isRewardAsset(address)', asset) else None,
                            self.balance(asset, self.router))
        return state

    def fail(self, target, sig, *args, error, sender=None, value=0, raw=None, label=None):
        before = self.snapshot_financial()
        receipt = self.send(target, sig, *args, sender=sender, error=error, value=value, raw=raw, label=label)
        self.check('failure left the books unchanged: ' + error, before == self.snapshot_financial())
        return receipt

    def call_fails(self, target, sig, *args, sender, error):
        """A failure only a deployed contract could cause, observed with eth_call from that contract."""
        data = self.data(sig, *args)
        answer = rpc_answer(self.url, 'eth_call', [{'from': sender, 'to': target, 'data': data}, 'latest'])
        failure = answer.get('error') or {}
        output = failure.get('data') or ''
        if isinstance(output, dict):
            output = output.get('data', '')
        expected = selector(error)
        self.observed_failures += 1
        append(self.run / 'calls.jsonl', {'phase': self.phase, 'branch': self.branch, 'from': sender, 'to': target,
                                          'input': data, 'expectedError': error, 'output': output})
        self.check('call from a deployed contract fails: ' + error, str(output).startswith(expected),
                   expected=expected, output=str(output)[:202])

    # ------------------------------------------------------------------
    # Genesis fee and recovery checks on every successful transaction
    # ------------------------------------------------------------------

    def fee_context(self):
        router = self.router
        flags = {}
        for asset in (B['statics'], B['weth']):
            registered = self.one(router, 'isRewardAsset(address)', asset)
            flags[asset.lower()] = bool(registered and self.one(router, 'rewardAssetEnabled(address)', asset))
        treasury = address(self.one(router, 'genesisTreasury()'))
        return {'router': router, 'share': self.one(router, 'genesisRewardShareBps()'),
                'weight': self.one(router, 'totalEffectiveWeight()'), 'flags': flags, 'treasury': treasury,
                'balances': {a.lower(): self.balance(a, treasury) for a in (B['statics'], B['weth'])}}

    def check_fee_events(self, receipt, context, target):
        harvested = topic('GenesisFeesHarvested(address,uint256,uint256,uint256)')
        recovered = topic('GenesisRecoveryAccrued(address,uint256,uint256,uint256)')
        forfeited = topic('OperatorRegistrationForfeited(uint256,address,uint64,uint16,uint256)')
        to_treasury = {a.lower(): 0 for a in (B['statics'], B['weth'])}
        forfeiture_seen = False
        for log in receipt['logs']:
            if log['address'].lower() != context['router'].lower():
                continue
            head = log['topics'][0]
            if head == forfeited:
                forfeiture_seen = True
            if head not in (harvested, recovered):
                continue
            amount, operator, treasury = words(log['data'])[:3]
            self.check('Genesis value splits without remainder', operator + treasury == amount, amount=amount)
            if head == harvested:
                asset = address(int(log['topics'][1], 16))
                share = amount * context['share'] // BPS
                eligible = context['flags'].get(asset, False) and context['weight'] > 0
                if eligible and not forfeiture_seen:
                    self.check('fee collection gives Operators exactly the Operator Share', operator == share,
                               asset=asset, amount=amount, operator=operator, share=context['share'])
                elif not context['flags'].get(asset, False) or context['weight'] == 0:
                    self.check('fees with no eligible weight go to the Treasury', operator == 0, asset=asset)
                else:
                    self.check('fee collection after a forfeiture', operator in (0, share), asset=asset)
            else:
                asset = B['statics'].lower()
                expected = amount if context['flags'][asset] else 0
                self.check('recovery is credited to Operators unless STATICS takes no deposits', operator == expected,
                           amount=amount, operator=operator)
            to_treasury[asset] += treasury
        if target and target.lower() in (context['router'].lower(), B['timelock'].lower()):
            for asset, amount in to_treasury.items():
                delta = self.balance(asset, context['treasury']) - context['balances'][asset]
                self.check('Treasury receives exactly its part', delta == amount, asset=asset, delta=delta,
                           expected=amount)

    # ------------------------------------------------------------------
    # Governance and the Genesis Owner
    # ------------------------------------------------------------------

    def schedule(self, target, data, error=None):
        salt = '0x' + hashlib.sha256(f'{self.token}:{len(self.records)}:{data}'.encode()).hexdigest()
        self.send(B['timelock'], 'schedule(address,uint256,bytes,bytes32,bytes32,uint256)', target, 0, data, Z32,
                  salt, DELAY, sender=B['safe'], error=error, label='schedule ' + data[:10])
        return (target, 0, data, Z32, salt)

    def execute(self, operation, error=None, label=None):
        label = label or 'execute ' + operation[2][:10]
        sig = 'execute(address,uint256,bytes,bytes32,bytes32)'
        if error:
            return self.fail(B['timelock'], sig, *operation, error=error, sender=self.actor['keeper'], label=label)
        return self.send(B['timelock'], sig, *operation, sender=self.actor['keeper'], label=label)

    def governed(self, target, sig, *args, error=None, early=False, raw=None):
        """Schedules on the deployed router timelock as its proposer, waits out the delay and executes."""
        operation = self.schedule(target, raw if raw is not None else self.data(sig, *args))
        if early:
            self.execute(operation, error='TimelockUnexpectedOperationState(bytes32,bytes32)',
                         label='execute before the delay')
        self.warp(DELAY + 1)
        return self.execute(operation, error=error, label='execute ' + (sig or 'cut'))

    # ------------------------------------------------------------------
    # Contracts
    # ------------------------------------------------------------------

    def artifact(self, name):
        matches = list(self.out.glob(f'*/{name}.json'))
        if len(matches) != 1:
            raise RehearsalFailure(f'ambiguous or missing artifact {name}')
        return json.loads(matches[0].read_text())

    def deploy(self, name, signature=None, *args, label=None):
        artifact = self.artifact(name)
        init = artifact['bytecode']['object']
        if signature:
            init += command(['cast', 'abi-encode', signature, *map(str, args)])[2:]
        receipt = self.send(None, raw=init, label=label or 'deploy ' + name, sender=self.actor['deployer'])
        deployed = receipt['contractAddress']
        code = rpc(self.url, 'eth_getCode', [deployed, 'latest'])
        self.check('runtime matches the build: ' + name, runtime_matches(artifact, code))
        self.deployments[deployed.lower()] = {'contract': name, 'runtimeHash': command(['cast', 'keccak', code])}
        dump(self.run / 'deployments.json', self.deployments)
        return deployed

    def mint(self, asset, amount, to=None):
        if self.deployments.get(asset.lower(), {}).get('contract') not in SYNTHETIC_TOKENS:
            raise RehearsalFailure('minting is restricted to synthetic assets deployed by this run')
        self.send(asset, 'mint(address,uint256)', to or self.actor['contributor'], amount)

    # ------------------------------------------------------------------
    # Audit
    # ------------------------------------------------------------------

    def scan(self, router=None):
        router = router or self.router
        assets = self.assets(router)
        output = self.raw_view(self.probe, self.data('scan(address,address[])', router, '[' + ','.join(assets) + ']'))
        ws = words(output)
        base = ws[0] // 32
        weight, registered, stale = ws[base], ws[base + 1], ws[base + 2]
        pending = array(ws, ws[0] + ws[base + 3])
        return assets, weight, registered, stale, dict(zip(assets, pending))

    def audit(self, label, router=None):
        router = router or self.router
        assets, weight, registered, stale, pending = self.scan(router)
        total = self.one(router, 'totalEffectiveWeight()')
        self.check(label + ': Total Weight is the sum of all Operators', weight == total, weight=weight, total=total)
        self.check(label + ': at most 64 unique assets', len(set(assets)) == len(assets) <= 64
                   and self.one(router, 'rewardAssetCount()') == len(assets)
                   and all(address(self.one(router, 'rewardAssetAt(uint256)', i)) == a for i, a in enumerate(assets)))
        for asset in assets:
            b = self.book(asset, router)
            held = b[5]
            self.check(label + ': held forfeiture view agrees with the book',
                       self.view(router, 'heldForfeiture(address)', asset) == b[5:7], asset=asset)
            bal = self.balance(asset, router)
            expired = self.one(router, 'expiredRewards(address)', asset)
            self.check(label + ': added = claimed + liability + expired', b[2] == b[3] + b[4] + expired,
                       asset=asset, added=b[2], claimed=b[3], liability=b[4], expired=expired)
            self.check(label + ': balance covers liability', bal >= b[4], asset=asset, balance=bal, liability=b[4])
            self.check(label + ': surplus is balance above liability',
                       self.one(router, 'availableSurplus(address)', asset) == bal - b[4], asset=asset)
            owed = pending[asset] + held
            self.check(label + ': pending and held never exceed liability', owed <= b[4], asset=asset, owed=owed,
                       liability=b[4])
            if stale == 0:
                self.check(label + ': only rounding is unassigned', b[4] - owed <= registered + 2, asset=asset,
                           unassigned=b[4] - owed, registered=registered)
            self.check(label + ': normalized remainders', b[1] < COLLECTION_SIZE * 12_500 and b[6] < RAY,
                       asset=asset)
            key = (router.lower(), asset)
            self.check(label + ': index never decreases', b[0] >= self.index_floor.get(key, 0), asset=asset)
            self.index_floor[key] = b[0]
        return {'assets': assets, 'weight': weight, 'registered': registered, 'stale': stale}

    # ------------------------------------------------------------------
    # Run setup
    # ------------------------------------------------------------------

    def preflight(self):
        upstream = os.environ.get('ROBINHOOD_MAINNET')
        if not upstream:
            raise RehearsalFailure('Load ROBINHOOD_MAINNET from the private RPC configuration first')
        self.check('upstream chain ID', int(rpc(upstream, 'eth_chainId', []), 16) == CHAIN_ID)
        block = hex(self.args.block) if self.args.block else 'latest'
        self.anchor = rpc(upstream, 'eth_getBlockByNumber', [block, False])
        self.block = int(self.anchor['number'], 16)
        self.upstream_code = {}
        for name, who in B.items():
            code = rpc(upstream, 'eth_getCode', [who, self.anchor['number']])
            if name in DEPLOYED:
                self.check('deployed code at the anchor: ' + name, len(code) > 2)
            self.upstream_code[name] = command(['cast', 'keccak', code]) if len(code) > 2 else None
        # A retrievable header is not enough: the state at the anchor must execute.
        rpc(upstream, 'eth_call', [{'to': B['collection'], 'data': self.data('ownerOf(uint256)', 1)},
                                   self.anchor['number']])

    def export_source(self):
        """Copies the tracked (and untracked, unignored) working tree; submodules are linked, not copied."""
        listed = command(['git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard'], cwd=ROOT)
        digest = hashlib.sha256()
        for relative in sorted(set(filter(None, listed.split('\0')))):
            if relative == 'lib' or relative.startswith('lib/'):
                continue
            path = ROOT / relative
            if not path.is_file() or path.is_symlink():
                continue
            destination = self.source / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(path, destination)
            digest.update(relative.encode() + b'\0' + hashlib.sha256(path.read_bytes()).digest())
        (self.source / 'lib').symlink_to(ROOT / 'lib', target_is_directory=True)
        dirty = command(['git', 'status', '--porcelain'], cwd=ROOT)
        return {'commit': command(['git', 'rev-parse', 'HEAD'], cwd=ROOT), 'dirty': bool(dirty),
                'dirtyPaths': dirty.splitlines(), 'treeHash': digest.hexdigest()}

    def build(self):
        config = json.loads(command(['forge', 'config', '--json'], env=self.build_env, cwd=self.source))
        settings = {key: config.get(key) for key in ('solc', 'evm_version', 'optimizer', 'optimizer_runs', 'via_ir',
                                                      'bytecode_hash', 'cbor_metadata', 'out')}
        self.check('release metadata settings', settings['bytecode_hash'] == 'ipfs' and settings['cbor_metadata']
                   is True and Path(settings['out']).resolve() == self.out.resolve(), settings=settings)
        (self.run / 'build.log').write_text(redact(command(['forge', 'build'], env=self.build_env, cwd=self.source)))
        metadata = command(['bash', 'scripts/check-metadata.sh'], env=self.build_env, cwd=self.source)
        self.check('ten release artifacts carry an IPFS metadata hash', metadata.startswith('10 artifacts'))
        return settings

    def start_fork(self):
        with socket.socket() as sock:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.bind(('127.0.0.1', self.args.port))
        self.token = int.from_bytes(os.urandom(12), 'big')
        subprocess.Popen([sys.executable, '-I', str(Path(__file__).resolve()), 'serve', str(self.run), '--block',
                          str(self.block), '--port', str(self.args.port), '--token', str(self.token)], cwd=ROOT,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        for _ in range(240):
            try:
                if 'anvil' in rpc(self.url, 'web3_clientVersion', []).lower():
                    break
            except RehearsalFailure:
                time.sleep(.5)
        else:
            raise RehearsalFailure('Anvil startup deadline exceeded; see the redacted service log')
        self.check('local chain ID', int(rpc(self.url, 'eth_chainId', []), 16) == CHAIN_ID)
        self.check('local fork anchor', rpc(self.url, 'eth_getBlockByNumber', [hex(self.block), False])['hash']
                   == self.anchor['hash'])
        rpc(self.url, 'anvil_setBalance', [MARKER, hex(self.token)])
        self.guard()
        # Familiar development addresses can carry real delegated code at the anchor, so actors are per run.
        self.actor = {role: self.fresh_account(role) for role in ACTORS}
        self.impersonate(B['safe'])

    def prepare(self):
        self.prepare_build()
        self.prepare_fork()

    def prepare_build(self):
        self.preflight()
        source = self.export_source()
        self.begin('release build')
        settings = self.build()
        self.metadata = {
            'kind': self.kind, 'source': source, 'chainId': CHAIN_ID,
            'fork': {key: self.anchor[key] for key in ('number', 'hash', 'timestamp')},
            'bindings': B, 'upstreamCodeHashes': self.upstream_code, 'compilerSettings': settings,
            'compilerVersion': self.artifact('OperatorFeeRouterDiamond')['metadata']['compiler']['version'],
            'tools': {tool: command([tool, '--version']).splitlines()[0] for tool in ('forge', 'cast', 'anvil')},
            'seed': getattr(self.args, 'seed', None), 'steps': getattr(self.args, 'steps', None),
            'assumptions': ['Anvil impersonation; no Safe signature is checked',
                            'synthetic hostile tokens are labeled and never stand in for live tokens',
                            'no deployed contract code or storage is replaced'],
            'status': 'running'}
        dump(self.run / 'manifest.json', self.metadata)

    def prepare_fork(self):
        self.begin('owned fork')
        self.start_fork()
        self.metadata['actors'] = self.actor
        dump(self.run / 'manifest.json', self.metadata)
        self.probe = self.deploy('DiamondRehearsalProbe')

    def report(self, status, failure=None):
        successes = sum(int(r['receipt']['status'], 16) == 1 for r in self.records)
        summary = {'status': status, 'phase': self.phase, 'branch': self.branch, 'transactions': len(self.records),
                   'successfulReceipts': successes, 'expectedReverts': len(self.records) - successes,
                   'checks': len(self.checks), 'passedChecks': sum(c['passed'] for c in self.checks),
                   'recordedReads': self.reads, 'observedCallFailures': self.observed_failures,
                   'failure': failure}
        dump(self.run / 'summary.json', summary)
        if hasattr(self, 'metadata'):
            self.metadata['status'] = status
            dump(self.run / 'manifest.json', self.metadata)
        print(json.dumps(summary, indent=2), flush=True)
        return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest='action', required=True)
    run = commands.add_parser('run')
    run.add_argument('--port', type=int, default=18664)
    run.add_argument('--block', type=int)
    run.add_argument('--seed', type=int, default=4663)
    run.add_argument('--steps', type=int, default=160)
    upgrade = commands.add_parser('upgrade')
    upgrade.add_argument('cut')
    upgrade.add_argument('--manifest')
    upgrade.add_argument('--port', type=int, default=18665)
    upgrade.add_argument('--block', type=int)
    service = commands.add_parser('serve')
    service.add_argument('directory')
    service.add_argument('--block', type=int, required=True)
    service.add_argument('--port', type=int, required=True)
    service.add_argument('--token', required=True)
    stopping = commands.add_parser('stop')
    stopping.add_argument('directory')
    args = parser.parse_args()
    if args.action == 'serve':
        return serve(args)
    if args.action == 'stop':
        return stop(args)
    sys.path.insert(0, str(HERE))
    if args.action == 'upgrade':
        from upgrade import rehearse_upgrade
        return rehearse_upgrade(args)
    from scenarios import Rehearsal
    campaign = Rehearsal(args)
    try:
        campaign.prepare()
        campaign.exercise()
        complete = args.steps >= 160 and not campaign.metadata['source']['dirty']
        campaign.report('complete' if complete else 'diagnostic')
        from verify import validate
        dump(campaign.run / 'offline-verification.json', validate(campaign.run, require_complete=complete))
    except Exception as exc:
        campaign.report('failed', redact(f'{type(exc).__name__}: {exc}'))
        print(f'Stop the fork with: rehearse.py stop {campaign.run}', flush=True)
        raise SystemExit(1)
    print(f'Stop the fork with: rehearse.py stop {campaign.run}', flush=True)


if __name__ == '__main__':
    sys.exit(main())
