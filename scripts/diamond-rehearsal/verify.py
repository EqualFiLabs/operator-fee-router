#!/usr/bin/env python3
"""Checks a rehearsal run's retained evidence offline, without a fork or an RPC endpoint.

    verify.py RUN_DIRECTORY [--diagnostic]

A full run must be complete: committed source, at least 160 seeded steps, every check passed, every transaction's
receipt, transaction and trace consistent, every expected failure reverted in its root call with the recorded
selector, and every installed selector exercised. An upgrade check passes, or is rejected at exactly one step.
"""
import argparse
import json
from pathlib import Path

RUN_PHASES = (
    'release deployment with the real tooling', 'before the Genesis Handoff', 'Genesis Handoff',
    'registration and maturity', 'deposits, claims and receivers',
    'transfers, late purchases, vault returns and activation', 'pool fees from real swaps',
    'real credit default and recovery', 'hostile tokens, donations, claim-only assets and expiry', 'seeded sequence',
    '64 reward assets and their gas', 'the consumer role moves away and back',
    'the distributor role moves away while Operators are registered',
    'the distributor role moves to a second router at zero weight', 'cuts and the upgrade check', 'upgrade check',
    'authority handover, finalization and renouncing', 'selector coverage')
SOAK_ACTIONS = {'deposit', 'claim', 'sale', 'round trip', 'sync', 'register', 'fees', 'time', 'donation',
                'unauthorized', 'batch claim'}
MINIMUM_STEPS = 160


class EvidenceError(AssertionError):
    pass


def require(condition, message):
    if not condition:
        raise EvidenceError(message)


def load(run, name):
    try:
        return json.loads((run / name).read_text())
    except (OSError, json.JSONDecodeError):
        raise EvidenceError(f'missing or unreadable {name}') from None


def lines(run, name):
    path = run / name
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text().splitlines() if line.strip()]


def committed_node(trace, path):
    """The call at `path`, provided neither it nor any frame above it reverted."""
    node = trace
    require(not node.get('error'), 'a reverted root is credited as a committed call')
    for index in path:
        calls = node.get('calls') or []
        require(isinstance(index, int) and 0 <= index < len(calls), 'coverage call path does not exist')
        node = calls[index]
        require(not node.get('error'), 'a rolled-back nested call is credited as committed')
    return node


def validate(run, require_complete=True):
    run = Path(run)
    manifest, summary = load(run, 'manifest.json'), load(run, 'summary.json')
    checks = lines(run, 'checks.jsonl')
    kind = manifest.get('kind')
    require(kind in ('run', 'upgrade'), 'unknown run kind')
    require(checks, 'no checks recorded')
    require(summary.get('checks') == len(checks), 'check count mismatch')
    require(summary.get('passedChecks') == sum(c['passed'] is True for c in checks), 'passed check count mismatch')
    require(manifest.get('status') == summary.get('status'), 'manifest and summary disagree on the status')

    rejected = False
    if kind == 'run':
        if require_complete:
            require(summary['status'] == 'complete', 'the run did not complete')
            require(not manifest['source']['dirty'], 'a run from uncommitted source is diagnostic')
            require(manifest.get('steps', 0) >= MINIMUM_STEPS, 'fewer seeded steps than a complete run needs')
        else:
            require(summary['status'] in ('complete', 'diagnostic'), 'the run did not finish')
        require(all(c['passed'] is True for c in checks), 'a check failed')
        phases = {c['phase'] for c in checks}
        missing = [p for p in RUN_PHASES if p not in phases]
        require(not missing, 'missing scenario phases: ' + ', '.join(missing))
    else:
        require(summary['status'] in ('passed', 'rejected'), 'the upgrade check did not finish')
        rejected = summary['status'] == 'rejected'
        report = load(run, 'upgrade-check.json')
        require(report['passed'] is (not rejected), 'the upgrade report disagrees with the status')
        failed = [c for c in checks if c['passed'] is not True]
        if rejected:
            require(len(failed) <= 1 and (not failed or failed[0] is checks[-1]), 'only the failing step may fail')
            require(report['failedStep'], 'a rejected cut names its failing step')
        else:
            require(not failed, 'a check failed')

    records = sorted(run.glob('tx-*.json'))
    require(len(records) == summary['transactions'], 'missing transaction evidence')
    selectors = [c for c in checks if c['check'].startswith('exact revert selector') and c['passed'] is True]
    successes = failures = 0
    by_sequence = {}
    for n, path in enumerate(records, 1):
        record = json.loads(path.read_text())
        require(record['sequence'] == n, 'transaction sequence gap')
        by_sequence[n] = record
        receipt, tx, trace = record['receipt'], record['transaction'], record['trace']
        require(receipt['transactionHash'] == tx['hash'], 'receipt and transaction disagree')
        require(receipt['blockHash'] == tx['blockHash'] and receipt['blockNumber'] == tx['blockNumber'],
                'receipt and transaction disagree on inclusion')
        ok = int(receipt['status'], 16) == 1
        expected = record['expectedError']
        if ok:
            successes += 1
            require(expected is None, 'an expected failure succeeded')
            require(not trace.get('error'), 'a successful receipt has a reverted root call')
        else:
            failures += 1
            require(trace.get('error'), 'a reverted receipt lacks a reverted root call')
            if expected is None:
                require(rejected and n == len(records), 'an unexpected revert')
            elif expected != '*':
                output = trace.get('output', '0x')
                require(any(output.startswith(c['expected']) and c['output'] == output[:202] for c in selectors),
                        'an expected failure has no matching selector check')
    require(successes == summary['successfulReceipts'] and failures == summary['expectedReverts'],
            'receipt count mismatch')

    if kind == 'run':
        actions = load(run, 'soak-actions.json')
        require(len(actions) == manifest['steps'], 'incomplete seeded sequence')
        require({a['action'] for a in actions} == SOAK_ACTIONS or manifest['steps'] < len(SOAK_ACTIONS),
                'an action class of the seeded sequence never ran')
        coverage = load(run, 'selector-coverage.json')
        require(coverage, 'missing selector coverage')
        for sel, row in coverage.items():
            require(row['successfulTransactions'] or row['committedCalls'] or row['reads'],
                    'unexercised selector: ' + row['function'])
            for number in row['successfulTransactions']:
                record = by_sequence[number]
                require(int(record['receipt']['status'], 16) == 1, 'a reverted transaction is credited as success')
                require(record['transaction']['input'].lower().startswith(sel), 'coverage selector mismatch')
            for call in row['committedCalls']:
                record = by_sequence[call['transaction']]
                require(int(record['receipt']['status'], 16) == 1, 'a reverted transaction is credited as success')
                node = committed_node(record['trace'], call['callPath'])
                require((node.get('input') or '').lower().startswith(sel), 'coverage selector mismatch')
        require((run / 'source/deployments/4663/operator-fee-router-diamond.json').exists(),
                'the finalizer wrote no final record')
        require(not (run / 'tampered/operator-fee-router-diamond.json').exists(),
                'a tampered candidate produced a record')
        reads = len(lines(run, 'reads.jsonl'))
        require(reads == summary['recordedReads'], 'read count mismatch')
    return {'status': 'verified', 'kind': kind, 'outcome': summary['status'], 'transactions': len(records),
            'checks': len(checks), 'expectedFailures': failures}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('directory')
    parser.add_argument('--diagnostic', action='store_true', help='accept a diagnostic run')
    arguments = parser.parse_args()
    print(json.dumps(validate(arguments.directory, require_complete=not arguments.diagnostic), indent=2))
