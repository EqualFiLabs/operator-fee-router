import copy
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('verify', Path(__file__).with_name('verify.py'))
v = importlib.util.module_from_spec(spec)
spec.loader.exec_module(v)

SELECTOR = '0xabcdef01'
ERROR = '0x82b42900'


def transaction(sequence, status, trace, expected=None, to='0x' + '33' * 20, data=SELECTOR):
    return {'sequence': sequence, 'expectedError': expected, 'label': 'test',
            'receipt': {'transactionHash': f'tx{sequence}', 'blockHash': 'block', 'blockNumber': '0x1',
                        'status': status},
            'transaction': {'hash': f'tx{sequence}', 'blockHash': 'block', 'blockNumber': '0x1', 'to': to,
                            'input': data},
            'trace': trace}


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.run = Path(self.temp.name)
        (self.run / 'source/deployments/4663').mkdir(parents=True)
        (self.run / 'source/deployments/4663/operator-fee-router-diamond.json').write_text('{}')
        (self.run / 'tampered').mkdir()
        self.manifest = {'kind': 'run', 'status': 'complete', 'steps': 160, 'source': {'dirty': False}}
        self.checks = [{'phase': p, 'check': 'state', 'passed': True} for p in v.RUN_PHASES]
        self.checks.append({'phase': 'registration and maturity', 'check': 'exact revert selector: Unauthorized(address)',
                            'passed': True, 'expected': ERROR, 'output': ERROR + '00' * 32})
        self.transactions = [transaction(1, '0x1', {}),
                             transaction(2, '0x0', {'error': 'execution reverted', 'output': ERROR + '00' * 32},
                                         expected='Unauthorized(address)')]
        self.coverage = {SELECTOR: {'function': 'Facet.f()', 'successfulTransactions': [1], 'committedCalls': [],
                                    'reads': 0}}
        self.actions = [{'action': sorted(v.SOAK_ACTIONS)[i % len(v.SOAK_ACTIONS)]} for i in range(160)]
        self.summary = None
        self.write_all()

    def tearDown(self):
        self.temp.cleanup()

    def write_all(self):
        for path in self.run.glob('tx-*.json'):
            path.unlink()
        for record in self.transactions:
            (self.run / f'tx-{record["sequence"]:05d}.json').write_text(json.dumps(record))
        (self.run / 'checks.jsonl').write_text(''.join(json.dumps(c) + '\n' for c in self.checks))
        (self.run / 'reads.jsonl').write_text('')
        status = self.manifest['status']
        summary = {'status': status, 'checks': len(self.checks),
                   'passedChecks': sum(c['passed'] is True for c in self.checks),
                   'transactions': len(self.transactions),
                   'successfulReceipts': sum(t['receipt']['status'] == '0x1' for t in self.transactions),
                   'expectedReverts': sum(t['receipt']['status'] == '0x0' for t in self.transactions),
                   'recordedReads': 0}
        for name, value in (('manifest.json', self.manifest), ('summary.json', summary),
                            ('selector-coverage.json', self.coverage), ('soak-actions.json', self.actions)):
            (self.run / name).write_text(json.dumps(value))

    def rejects(self):
        self.write_all()
        with self.assertRaises(AssertionError):
            v.validate(self.run)

    def test_a_complete_run_verifies(self):
        self.assertEqual(v.validate(self.run)['status'], 'verified')

    def test_uncommitted_source_is_only_diagnostic(self):
        self.manifest['source'] = {'dirty': True}
        self.rejects()
        self.manifest['status'] = 'diagnostic'
        self.write_all()
        self.assertEqual(v.validate(self.run, require_complete=False)['outcome'], 'diagnostic')

    def test_a_short_sequence_is_not_complete(self):
        self.manifest['steps'] = 20
        self.rejects()

    def test_a_failed_check_cannot_pass(self):
        self.checks[0]['passed'] = False
        self.rejects()

    def test_a_missing_phase_cannot_pass(self):
        self.checks = [c for c in self.checks if c['phase'] != 'Genesis Handoff']
        self.rejects()

    def test_a_missing_transaction_cannot_pass(self):
        self.write_all()
        (self.run / 'tx-00001.json').unlink()
        with self.assertRaises(AssertionError):
            v.validate(self.run)

    def test_an_unexpected_revert_cannot_pass(self):
        self.transactions[1]['expectedError'] = None
        self.rejects()

    def test_an_expected_failure_needs_its_selector_check(self):
        self.transactions[1]['trace']['output'] = '0x12345678'
        self.rejects()

    def test_a_reverted_root_is_not_success(self):
        self.transactions[0]['trace'] = {'error': 'execution reverted'}
        self.rejects()

    def test_inclusion_mismatch_cannot_pass(self):
        self.transactions[0]['transaction']['blockHash'] = 'another'
        self.rejects()

    def test_an_unexercised_selector_cannot_pass(self):
        self.coverage[SELECTOR]['successfulTransactions'] = []
        self.rejects()

    def test_a_reverted_transaction_is_not_coverage(self):
        self.coverage[SELECTOR]['successfulTransactions'] = [2]
        self.rejects()

    def test_a_nested_call_under_a_reverted_frame_is_not_coverage(self):
        self.transactions[0]['trace'] = {'calls': [{'error': 'reverted', 'calls': [{'input': SELECTOR}]}]}
        self.coverage[SELECTOR] = {'function': 'Facet.f()', 'successfulTransactions': [], 'reads': 0,
                                   'committedCalls': [{'transaction': 1, 'callPath': [0, 0]}]}
        self.rejects()

    def test_a_committed_nested_call_is_coverage(self):
        self.transactions[0]['trace'] = {'calls': [{'calls': [{'input': SELECTOR}]}]}
        self.coverage[SELECTOR] = {'function': 'Facet.f()', 'successfulTransactions': [], 'reads': 0,
                                   'committedCalls': [{'transaction': 1, 'callPath': [0, 0]}]}
        self.write_all()
        self.assertEqual(v.validate(self.run)['status'], 'verified')

    def test_an_unexercised_action_class_cannot_pass(self):
        self.actions = [{'action': 'deposit'}] * 160
        self.rejects()

    def test_a_record_from_a_tampered_candidate_cannot_pass(self):
        (self.run / 'tampered/operator-fee-router-diamond.json').write_text('{}')
        self.rejects()

    def upgrade_run(self, status, failing):
        self.manifest = {'kind': 'upgrade', 'status': status, 'source': {'dirty': False}}
        self.checks = [{'phase': 'upgrade check', 'check': 'state', 'passed': True},
                       {'phase': 'registration and maturity', 'check': 'exact revert selector: Unauthorized(address)',
                        'passed': True, 'expected': ERROR, 'output': ERROR + '00' * 32}]
        self.checks += [{'phase': 'upgrade check', 'check': 'step', 'passed': False}] * failing
        (self.run / 'upgrade-check.json').write_text(json.dumps(
            {'passed': status == 'passed', 'failedStep': None if status == 'passed' else 'Operator transfer'}))
        self.write_all()

    def test_an_upgrade_check_passes_or_is_rejected_at_one_step(self):
        self.upgrade_run('passed', 0)
        self.assertEqual(v.validate(self.run)['outcome'], 'passed')
        self.transactions.append(transaction(3, '0x0', {'error': 'execution reverted', 'output': '0x08c379a0'}))
        self.upgrade_run('rejected', 1)
        self.assertEqual(v.validate(self.run)['outcome'], 'rejected')

    def test_a_rejected_upgrade_fails_only_at_its_last_step(self):
        self.upgrade_run('rejected', 2)
        with self.assertRaises(AssertionError):
            v.validate(self.run)
        failing = copy.deepcopy(self.transactions)
        failing.insert(0, transaction(1, '0x0', {'error': 'reverted'}))
        for n, record in enumerate(failing, 1):
            record['sequence'] = n
        self.transactions = failing
        self.upgrade_run('rejected', 1)
        with self.assertRaises(AssertionError):
            v.validate(self.run)


if __name__ == '__main__':
    unittest.main()
