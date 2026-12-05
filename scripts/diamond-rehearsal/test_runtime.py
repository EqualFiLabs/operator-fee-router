import importlib.util
import os
from pathlib import Path
import sys
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
spec = importlib.util.spec_from_file_location('rehearse', HERE / 'rehearse.py')
r = importlib.util.module_from_spec(spec)
sys.modules['rehearse'] = r
spec.loader.exec_module(r)


def bare_campaign():
    campaign = r.Campaign.__new__(r.Campaign)
    campaign.guard = lambda: None
    campaign.deployments = {}
    campaign.phase, campaign.branch = 'test', 'main'
    return campaign


class GuardTests(unittest.TestCase):
    def test_writes_need_a_plain_numeric_loopback_endpoint(self):
        for url in ('https://127.0.0.1:8545', 'http://localhost:8545', 'http://127.0.0.1.evil:8545',
                    'http://127.0.0.1:8545@evil', 'http://user@127.0.0.1:8545', 'http://127.0.0.1:8545/api',
                    'http://127.0.0.1:8545?upstream=1', 'http://[::1]:8545', 'http://127.0.0.1',
                    'http://127.0.0.1:8545/', 'http://127.0.0.1:08545'):
            with self.subTest(url=url), self.assertRaises(ValueError):
                r.local_url(url)
        r.local_url('http://127.0.0.1:18664')

    def test_endpoints_do_not_survive_redaction(self):
        with mock.patch.dict(os.environ, {'ROBINHOOD_MAINNET': 'secret-endpoint-value'}):
            text = r.redact('fork of secret-endpoint-value via wss://node.invalid/key and https://x.invalid/?k=1')
        for leaked in ('secret-endpoint-value', 'node.invalid', 'x.invalid', 'k=1'):
            self.assertNotIn(leaked, text)

    def test_tools_never_inherit_the_upstream_endpoint(self):
        with mock.patch.dict(os.environ, {'ROBINHOOD_MAINNET': 'upstream', 'ETH_RPC_URL': 'other',
                                          'COPY_OF_ENDPOINT': 'upstream', 'UNRELATED': 'kept'}):
            env = r.tool_env({'FOUNDRY_OUT': '/out'})
        self.assertNotIn('ROBINHOOD_MAINNET', env)
        self.assertNotIn('ETH_RPC_URL', env)
        self.assertNotIn('COPY_OF_ENDPOINT', env)
        self.assertEqual(env['UNRELATED'], 'kept')
        self.assertEqual(env['FOUNDRY_OUT'], '/out')

    def test_code_and_storage_of_deployed_contracts_are_never_replaced(self):
        campaign = bare_campaign()
        for method in ('anvil_setCode', 'anvil_setStorageAt', 'anvil_setNonce', 'anvil_reset', 'eth_sendTransaction'):
            with self.subTest(method=method), self.assertRaises(ValueError):
                campaign.mutate(method, [r.B['vault'], '0x00'])

    def test_deployed_contracts_never_send_or_take_gas(self):
        campaign = bare_campaign()
        for name in r.DEPLOYED:
            with self.subTest(name=name):
                with self.assertRaises(r.RehearsalFailure):
                    campaign.impersonate(r.B[name])
                with self.assertRaises(ValueError):
                    campaign.mutate('anvil_setBalance', [r.B[name].lower(), '0x1'])

    def test_only_synthetic_tokens_deployed_by_the_run_are_minted(self):
        campaign = bare_campaign()
        for asset in (r.B['statics'], r.B['weth']):
            with self.subTest(asset=asset), self.assertRaises(r.RehearsalFailure):
                campaign.mint(asset, 1)
        campaign.deployments = {'0x' + '11' * 20: {'contract': 'OperatorFeeRouterDiamond'}}
        with self.assertRaises(r.RehearsalFailure):
            campaign.mint('0x' + '11' * 20, 1)


class EncodingTests(unittest.TestCase):
    def test_malformed_abi_responses_are_rejected(self):
        with self.assertRaises(ValueError):
            r.words('0x01')
        self.assertEqual(r.words('0x' + '00' * 31 + '01'), [1])

    def test_dynamic_arrays_decode_from_their_offsets(self):
        data = [0x40, 0xa0, 2, 7, 9, 1, 5]
        self.assertEqual(r.array(data, data[0]), [7, 9])
        self.assertEqual(r.array(data, data[1]), [5])

    def test_runtime_match_ignores_only_immutable_spans(self):
        artifact = {'deployedBytecode': {'object': '0x0102030405',
                                         'immutableReferences': {'1': [{'start': 1, 'length': 2}]}}}
        self.assertTrue(r.runtime_matches(artifact, '0x01ffff0405'))
        self.assertFalse(r.runtime_matches(artifact, '0x01ffff0406'))
        self.assertFalse(r.runtime_matches(artifact, '0x01ffff04'))
        artifact['deployedBytecode']['immutableReferences'] = {}
        self.assertFalse(r.runtime_matches(artifact, '0x01ffff0405'))


if __name__ == '__main__':
    unittest.main()
