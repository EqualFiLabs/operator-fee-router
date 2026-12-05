"""The upgrade check: a proposed cut is executed through the router timelock on an owned fork, and then an Operator
transfer, a registration, a deposit, a fee collection and a claim must all succeed through the upgraded router.

A cut file looks like:

    {"cuts": [{"artifact": "OperatorFacet", "action": "replace", "selectors": "artifact"}],
     "init": null, "calldata": "0x"}

A facet is named by `artifact` (deployed on the fork from the run's build) or `address` (already on chain); a removal
names neither. `selectors` is a list of signatures or 4-byte selectors, or "artifact" for all of the artifact's
functions. `init` is null, an address or an artifact name.
"""
import json
from pathlib import Path
import re
import sys
import traceback

from rehearse import (B, MATURITY, RAY, ZERO, RehearsalFailure, address, dump, redact, rpc, selector, words)

POOL_FEE = 15_000
POOL_TICK_SPACING = 100
ACTIONS = {'add': 0, 'replace': 1, 'remove': 2}
CUT = 'diamondCut((address,uint8,bytes4[])[],address,bytes)'
ADDRESS = re.compile(r'^0x[0-9a-fA-F]{40}$')
SELECTOR = re.compile(r'^0x[0-9a-fA-F]{8}$')
HEX = re.compile(r'^0x(?:[0-9a-fA-F]{2})*$')
STEPS = ('Operator transfer', 'registration', 'deposit', 'fee collection', 'claim', 'invariants')


class CutError(ValueError):
    pass


def parse_cut(spec, methods, resolve=selector):
    """Validates a cut description. `methods(name)` returns an artifact's method identifiers; `resolve` turns a
    signature into its selector. Returns facets still to deploy by artifact name, and selectors as hex."""
    if not isinstance(spec, dict) or set(spec) - {'cuts', 'init', 'calldata'}:
        raise CutError('a cut has only "cuts", "init" and "calldata"')
    cuts = spec.get('cuts')
    if not isinstance(cuts, list) or not cuts:
        raise CutError('"cuts" must be a non-empty list')
    parsed, seen = [], set()
    for entry in cuts:
        if not isinstance(entry, dict) or set(entry) - {'artifact', 'address', 'action', 'selectors'}:
            raise CutError('a cut entry has only "artifact", "address", "action" and "selectors"')
        action = ACTIONS.get(entry.get('action'))
        if action is None:
            raise CutError('"action" must be add, replace or remove')
        artifact, where = entry.get('artifact'), entry.get('address')
        if action == ACTIONS['remove']:
            if artifact is not None or where not in (None, ZERO):
                raise CutError('a removal names no facet')
        elif (artifact is None) == (where is None):
            raise CutError('an add or replace names exactly one of "artifact" and "address"')
        if where is not None and not ADDRESS.match(str(where)):
            raise CutError('"address" must be an address')
        if artifact is not None and (not isinstance(artifact, str) or not re.fullmatch(r'[A-Za-z_][A-Za-z0-9_]*',
                                                                                         artifact)):
            raise CutError('"artifact" must be a contract name')
        requested = entry.get('selectors')
        if requested == 'artifact':
            if artifact is None:
                raise CutError('"selectors": "artifact" needs an artifact')
            selectors = sorted('0x' + value.lower() for value in methods(artifact).values())
        elif isinstance(requested, list) and requested:
            selectors = [item.lower() if SELECTOR.match(str(item)) else resolve(str(item)).lower()
                         for item in requested]
        else:
            raise CutError('"selectors" must be a non-empty list or "artifact"')
        if len(set(selectors)) != len(selectors) or seen & set(selectors):
            raise CutError('a selector appears twice')
        seen |= set(selectors)
        parsed.append({'artifact': artifact, 'address': where if action != ACTIONS['remove'] else ZERO,
                       'action': action, 'selectors': selectors})
    init, calldata = spec.get('init'), spec.get('calldata', '0x')
    if not isinstance(calldata, str) or not HEX.match(calldata):
        raise CutError('"calldata" must be hex')
    if init is None and calldata != '0x':
        raise CutError('calldata needs an initializer')
    if init is not None and not (ADDRESS.match(str(init)) or re.fullmatch(r'[A-Za-z_][A-Za-z0-9_]*', str(init))):
        raise CutError('"init" must be null, an address or an artifact name')
    return {'cuts': parsed, 'init': init, 'calldata': calldata}


def load_cut(spec, campaign):
    if not isinstance(spec, dict):
        spec = json.loads(Path(spec).read_text())
    return parse_cut(spec, lambda name: campaign.artifact(name)['methodIdentifiers'])


def encode_cuts(cuts):
    return '[' + ','.join(f"({c['address']},{c['action']},[{','.join(c['selectors'])}])" for c in cuts) + ']'


def apply_cut(campaign, parsed):
    """Deploys any artifact facets, then schedules and executes the cut through the router timelock."""
    cuts = []
    for entry in parsed['cuts']:
        entry = dict(entry)
        if entry['artifact']:
            entry['address'] = campaign.deploy(entry['artifact'], label='deploy cut facet ' + entry['artifact'])
        elif entry['action'] != ACTIONS['remove']:
            campaign.check('cut facet has code', rpc(campaign.url, 'eth_getCode', [entry['address'], 'latest'])
                           != '0x', facet=entry['address'])
        cuts.append(entry)
    init = parsed['init']
    if init is not None and not ADDRESS.match(init):
        init = campaign.deploy(init, label='deploy cut initializer ' + init)
    campaign.governed(campaign.router, CUT, encode_cuts(cuts), init or ZERO, parsed['calldata'])
    for entry in cuts:
        for sel in entry['selectors']:
            routed = address(campaign.one(campaign.router, 'facetAddress(bytes4)', sel))
            campaign.check('the cut routes as proposed', routed == entry['address'].lower(), selector=sel)
    return {'cuts': cuts, 'init': init, 'calldata': parsed['calldata']}


def post_cut_check(campaign, applied, mode):
    """Runs the required steps through the upgraded router.

    mode 'pass' requires every step to succeed; 'transfer-fails' requires the Operator transfer to revert and stops
    there; 'unknown' reports the first failing step instead of raising."""
    c, r = campaign, campaign.router
    report = {'cut': applied, 'mode': mode, 'steps': [], 'passed': False, 'failedStep': None}
    c.begin('upgrade check')
    holder = c.fresh_account('upgrade check holder')
    operator = c.find_free(1, start=1)[0]
    if mode == 'transfer-fails':
        c.transfer(operator, holder, error='Error(string)')
        report['failedStep'] = STEPS[0]
        report['steps'].append({'step': STEPS[0], 'passed': False})
        return report

    def transfer():
        c.transfer(operator, holder)

    def register():
        c.warp(MATURITY + 1)
        c.register(operator)

    def deposit():
        if c.balance(B['weth'], c.actor['contributor']) < 10**18:
            c.wrap(c.actor['contributor'], 10**19)
        c.deposit(B['weth'], 10**18)

    def fees():
        c.generate_fees(5 * 10**18)
        statics, weth = c.harvest('fee collection after the cut')
        c.check('the upgraded router collects pool fees', statics > 0 and weth > 0)

    def claim():
        paid = c.claim(operator, B['weth'])
        c.check('the new owner is paid through the upgraded router', paid > 0, paid=paid)

    def invariants():
        c.audit('after the cut')

    for name, step in zip(STEPS, (transfer, register, deposit, fees, claim, invariants)):
        try:
            step()
        except (AssertionError, RehearsalFailure) as failure:
            if mode != 'unknown':
                raise
            report['failedStep'] = name
            report['steps'].append({'step': name, 'passed': False, 'reason': redact(str(failure))[:600]})
            return report
        report['steps'].append({'step': name, 'passed': True})
    report['passed'] = True
    return report


def rehearse_upgrade(args):
    """Command-line entry: rehearses one proposed cut against a fresh deployment or a recorded live Diamond."""
    from scenarios import Rehearsal
    c = Rehearsal(args, kind='upgrade')
    report = None
    try:
        c.prepare_build()
        parsed = load_cut(args.cut, c)
        c.prepare_fork()
        if args.manifest:
            record = json.loads(Path(args.manifest).read_text())
            c.router, c.candidate = record['diamond'], record
            c.routers.append(c.router)
            c.begin('recorded Diamond')
            c.check('the recorded Diamond has code at the fork', rpc(c.url, 'eth_getCode', [c.router, 'latest'])
                    != '0x')
            c.check('the router timelock is the authority', address(c.one(c.router, 'authority()'))
                    == B['timelock'].lower())
            c.check('the router holds both Genesis roles', c.one(c.router, 'transferTrackingAvailable()') == 1
                    and c.one(c.router, 'genesisRecoveryReady()') == 1)
        else:
            c.deployment()
            c.begin('Genesis Handoff for the upgrade check')
            for asset in (B['statics'], B['weth']):
                c.register_asset(asset)
            c.handoff()
        c.begin('proposed cut')
        applied = apply_cut(c, parsed)
        report = post_cut_check(c, applied, mode='unknown')
        dump(c.run / 'upgrade-check.json', report)
        summary = c.report('passed' if report['passed'] else 'rejected',
                           None if report['passed'] else 'failed at ' + report['failedStep'])
        from verify import validate
        dump(c.run / 'offline-verification.json', validate(c.run))
        print(('The cut passed the upgrade check' if report['passed']
               else f'The cut failed the upgrade check at: {report["failedStep"]}'), flush=True)
        print(f'Stop the fork with: rehearse.py stop {c.run}', flush=True)
        return 0 if report['passed'] and summary['status'] == 'passed' else 1
    except (CutError, json.JSONDecodeError, OSError) as failure:
        c.report('failed', redact(f'invalid cut: {failure}'))
        return 2
    except Exception as failure:
        c.report('failed', redact(f'{type(failure).__name__}: {failure}'))
        print(redact(traceback.format_exc()), file=sys.stderr)
        if hasattr(c, 'token'):
            print(f'Stop the fork with: rehearse.py stop {c.run}', flush=True)
        return 1
