import importlib.util
from pathlib import Path
import sys
import unittest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
for name in ('rehearse', 'upgrade'):
    spec = importlib.util.spec_from_file_location(name, HERE / f'{name}.py')
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
u = sys.modules['upgrade']

METHODS = {'OperatorFacet': {'syncOperator(uint256)': 'a1b2c3d4', 'registerOperator(uint256)': '0a0b0c0d'}}
FACET = '0x' + '22' * 20


def parse(spec):
    return u.parse_cut(spec, METHODS.__getitem__, resolve=lambda signature: {'ping()': '0x5c36b186'}[signature])


class CutTests(unittest.TestCase):
    def test_artifact_replacement_takes_every_artifact_selector(self):
        parsed = parse({'cuts': [{'artifact': 'OperatorFacet', 'action': 'replace', 'selectors': 'artifact'}]})
        self.assertEqual(parsed['cuts'], [{'artifact': 'OperatorFacet', 'address': None, 'action': 1,
                                           'selectors': ['0x0a0b0c0d', '0xa1b2c3d4']}])
        self.assertEqual((parsed['init'], parsed['calldata']), (None, '0x'))

    def test_signatures_and_selectors_are_both_accepted(self):
        parsed = parse({'cuts': [{'address': FACET, 'action': 'add', 'selectors': ['ping()', '0xAABBCCDD']}]})
        self.assertEqual(parsed['cuts'][0]['selectors'], ['0x5c36b186', '0xaabbccdd'])

    def test_a_removal_routes_to_the_zero_address(self):
        parsed = parse({'cuts': [{'action': 'remove', 'selectors': ['0x5c36b186']}]})
        self.assertEqual(parsed['cuts'][0]['address'], u.ZERO)

    def test_encoding_lists_each_facet_action_and_selector(self):
        cuts = [{'address': FACET, 'action': 0, 'selectors': ['0x5c36b186', '0xaabbccdd']},
                {'address': u.ZERO, 'action': 2, 'selectors': ['0x01020304']}]
        self.assertEqual(u.encode_cuts(cuts), f'[({FACET},0,[0x5c36b186,0xaabbccdd]),({u.ZERO},2,[0x01020304])]')

    def test_malformed_cuts_are_rejected(self):
        bad = [
            {},
            {'cuts': []},
            {'cuts': [{'address': FACET, 'action': 'add', 'selectors': ['0x5c36b186']}], 'extra': 1},
            {'cuts': [{'address': FACET, 'action': 'upgrade', 'selectors': ['0x5c36b186']}]},
            {'cuts': [{'address': FACET, 'artifact': 'OperatorFacet', 'action': 'add', 'selectors': 'artifact'}]},
            {'cuts': [{'action': 'add', 'selectors': ['0x5c36b186']}]},
            {'cuts': [{'address': FACET, 'action': 'remove', 'selectors': ['0x5c36b186']}]},
            {'cuts': [{'address': '0x1234', 'action': 'add', 'selectors': ['0x5c36b186']}]},
            {'cuts': [{'address': FACET, 'action': 'add', 'selectors': 'artifact'}]},
            {'cuts': [{'address': FACET, 'action': 'add', 'selectors': []}]},
            {'cuts': [{'address': FACET, 'action': 'add', 'selectors': ['0x5c36b186', 'ping()']}]},
            {'cuts': [{'address': FACET, 'action': 'add', 'selectors': ['0x5c36b186']},
                      {'action': 'remove', 'selectors': ['0x5c36b186']}]},
            {'cuts': [{'address': FACET, 'action': 'add', 'selectors': ['0x5c36b186']}], 'calldata': '0x1234'},
            {'cuts': [{'address': FACET, 'action': 'add', 'selectors': ['0x5c36b186']}], 'init': FACET,
             'calldata': '0x123'},
            {'cuts': [{'address': FACET, 'action': 'add', 'selectors': ['0x5c36b186']}], 'init': 'not a name'},
            {'cuts': [{'artifact': '../OperatorFacet', 'action': 'add', 'selectors': ['0x5c36b186']}]},
        ]
        for spec in bad:
            with self.subTest(spec=spec), self.assertRaises(u.CutError):
                parse(spec)


if __name__ == '__main__':
    unittest.main()
