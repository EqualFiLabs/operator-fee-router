"""Exercise the Router Diamond manifest finalizer without signing or network access."""

import copy
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
FINALIZER = ROOT / "script/finalize-diamond-deployment.py"
TX = "0x" + "44" * 32
DIAMOND = "0x" + "d1" * 20
ALTERNATE_INIT = "0x" + "e9" * 20
FACETS = ["DiamondCutFacet", "DiamondLoupeFacet", "GovernanceFacet", "RewardAssetFacet", "RewardDepositFacet",
          "OperatorFacet", "RouterViewFacet", "GenesisFacet"]
INITIALIZE = "a1b2c3d4"


def load_finalizer():
    spec = importlib.util.spec_from_file_location("finalize_diamond_deployment", FINALIZER)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def addr(n):
    return "0x" + f"{n:02x}" * 20


def code(n):
    return "0x" + f"{n:02x}" * 32


def padded(n):
    return "0x" + "00" * 19 + f"{n:02x}"


CANDIDATE = {
    "chainId": 4663,
    "diamond": DIAMOND,
    "diamondCodehash": code(0xd1),
    "init": addr(0x1e),
    "initCodehash": code(0x1e),
    "authority": addr(0xa0),
    "operatorCollection": addr(0xc0),
    "activationRegistry": addr(0xc1),
    "operatorVault": addr(0xc2),
    "feeReceiver": addr(0xc3),
    "treasury": addr(0xc4),
    "genesisRewardShareBps": 4000,
    "facets": {name: {"address": addr(0x10 + i), "codehash": code(0x10 + i),
                      "selectors": [f"0x{i:02x}00000{j}" for j in range(2)]} for i, name in enumerate(FACETS)},
}


def bytecode(seed, metadata=True):
    """Distinct code ending in a CBOR trailer {"ipfs": bytes(34), "solc": bytes(3)} and its 51-byte length."""
    body = bytes([seed]) * 40
    if not metadata:
        return "0x" + body.hex()
    trailer = bytes.fromhex("a264697066735822") + bytes([seed]) * 34 + bytes.fromhex("64736f6c6343") + b"\x00\x08\x26"
    return "0x" + (body + trailer + len(trailer).to_bytes(2, "big")).hex()


def artifact(seed, methods, metadata=True):
    return {
        "bytecode": {"object": bytecode(seed, metadata), "linkReferences": {}},
        "deployedBytecode": {"object": bytecode(seed + 0x80, metadata), "linkReferences": {}},
        "methodIdentifiers": methods,
        "metadata": {"settings": {"metadata": {"bytecodeHash": "ipfs", "appendCBOR": True}}},
    }


ARTIFACTS = {
    "OperatorFeeRouterDiamond": artifact(0x01, {}),
    "OperatorFeeRouterInit": artifact(0x02, {"initialize((address,address,address,uint16))": INITIALIZE}),
}
ARTIFACTS.update({
    name: artifact(0x10 + i, {f"f{i}_{j}()": s[2:] for j, s in enumerate(CANDIDATE["facets"][name]["selectors"])})
    for i, name in enumerate(FACETS)
})

FORGE = r'''#!/usr/bin/env python3
import json, os, sys
if sys.argv[1:] != ["config", "--json"]: sys.exit(2)
print(json.dumps({"out": os.environ["FAKE_OUT"]}))
'''

CAST = r'''#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]
mode = os.environ.get("SCENARIO", "success")
candidate = json.loads(os.environ["CANDIDATE"])
artifacts = json.loads(os.environ["ARTIFACTS"])
facets = candidate["facets"]
if mode == "rpc-error":
    print("private endpoint failure", file=sys.stderr); sys.exit(1)

UPGRADED = "0x" + "5a" * 20

def live_facets():
    """The loupe's view: name -> (address, selectors), after the scenario's drift."""
    live = {name: (f["address"], list(f["selectors"])) for name, f in facets.items()}
    operator = live["OperatorFacet"]
    if mode == "upgraded": live["OperatorFacet"] = (UPGRADED, operator[1])
    if mode == "dropped-selector": live["OperatorFacet"] = (operator[0], operator[1][:-1])
    if mode == "missing-facet": del live["RouterViewFacet"]
    return live

def contract_at(address):
    if address.lower() == candidate["diamond"].lower(): return "OperatorFeeRouterDiamond", candidate["diamondCodehash"]
    if address.lower() in (candidate["init"].lower(), os.environ["ALTERNATE_INIT"].lower()):
        return "OperatorFeeRouterInit", candidate["initCodehash"]
    if mode == "upgraded" and address.lower() == UPGRADED: return "OperatorFacet", facets["OperatorFacet"]["codehash"]
    for name, facet in facets.items():
        if address.lower() == facet["address"].lower(): return name, facet["codehash"]
    return None, "0x" + "00" * 32

def emit(payload):
    if os.environ.get("RECEIPT_FORMAT") == "wrapped":
        payload = {"schema_version": 1, "success": mode != "failed-envelope", "data": payload, "errors": [],
                   "warnings": []}
    print(json.dumps(payload))

if a[0] == "chain-id":
    print(1 if mode == "wrong-chain" else 4663)
elif a[0] == "receipt":
    emit({"transactionHash": a[1], "status": "0x0" if mode == "reverted" else "0x1",
          "blockNumber": None if mode == "pending" else "0x10", "blockHash": "0x" + "77" * 32,
          "contractAddress": "0x" + "99" * 20 if mode == "wrong-address" else candidate["diamond"]})
elif a[0] == "tx":
    mined = os.environ["CREATION_INPUT"]
    if mode == "wrong-input": mined = mined[:-2] + ("01" if mined.endswith("00") else "00")
    emit({"hash": a[1], "to": "0x" + "98" * 20 if mode == "call-tx" else None, "input": mined})
elif a[0] == "codehash":
    value = contract_at(a[1])[1]
    if mode == "wrong-code" and a[1] == facets["OperatorFacet"]["address"]: value = "0x" + "ee" * 32
    if mode == "wrong-diamond-code" and a[1] == candidate["diamond"]: value = "0x" + "ee" * 32
    print(value)
elif a[0] == "code":
    name = contract_at(a[1])[0]
    if mode == "wrong-runtime" and name == "OperatorFacet": name = "RewardDepositFacet"
    print(artifacts[name]["deployedBytecode"]["object"] if name else "0x")
elif a[0] == "call":
    signature = a[2]
    if signature == "facetAddresses()(address[])":
        values = [address for address, _ in live_facets().values()]
        if mode == "extra-facet": values.append("0x" + "ab" * 20)
        print("[" + ", ".join(values) + "]")
    elif signature == "facetFunctionSelectors(address)(bytes4[])":
        selectors = next((s for address, s in live_facets().values() if address.lower() == a[3].lower()), [])
        if mode == "wrong-selectors": selectors = list(reversed(selectors))
        print("[" + ", ".join(selectors) + "]")
    elif signature == "facetAddress(bytes4)(address)":
        routed = next((address for address, s in live_facets().values() if a[3].lower() in s), "0x" + "00" * 20)
        if mode == "misrouted" and a[3].lower() == facets["OperatorFacet"]["selectors"][0]: routed = "0x" + "00" * 20
        print(routed)
    elif signature == "authority()(address)": print("0x" + "bb" * 20 if mode == "wrong-authority" else candidate["authority"])
    elif signature == "pendingAuthority()(address)": print("0x" + "00" * 20)
    elif signature == "finalized()(bool)": print("true" if mode == "finalized" else "false")
    elif signature == "maturityDelay()(uint64)": print("21600 [2.16e4]")
    elif signature == "feeReceiver()(address)":
        print("0x" + "cc" * 20 if mode == "wrong-fee-receiver" else candidate["feeReceiver"])
    elif signature == "genesisTreasury()(address)":
        print("0x" + "cd" * 20 if mode == "governance-changed" else candidate["treasury"])
    elif signature == "genesisRewardShareBps()(uint16)":
        print("5000 [5e3]" if mode == "governance-changed" else f"{candidate['genesisRewardShareBps']} [4e3]")
    elif signature == "transferTrackingAvailable()(bool)":
        print("false" if mode in ("before-handoff", "consumer-moved") else "true")
    elif signature == "genesisRecoveryReady()(bool)":
        print("false" if mode in ("before-handoff", "distributor-moved") else "true")
    else: print(candidate[signature.split("(")[0]])
else:
    sys.exit(2)
'''

# Reference output of `cast abi-encode "f(address,(address,uint8,bytes4[])[],address,bytes)"` for the values in
# test_constructor_encoding_matches_the_abi.
CONSTRUCTOR_ENCODING = (
    "00000000000000000000000000000000000000000000000000000000000000a0"
    "0000000000000000000000000000000000000000000000000000000000000080"
    "000000000000000000000000000000000000000000000000000000000000001e"
    "0000000000000000000000000000000000000000000000000000000000000240"
    "0000000000000000000000000000000000000000000000000000000000000002"
    "0000000000000000000000000000000000000000000000000000000000000040"
    "0000000000000000000000000000000000000000000000000000000000000100"
    "0000000000000000000000000000000000000000000000000000000000000010"
    "0000000000000000000000000000000000000000000000000000000000000000"
    "0000000000000000000000000000000000000000000000000000000000000060"
    "0000000000000000000000000000000000000000000000000000000000000002"
    "1f931c1c00000000000000000000000000000000000000000000000000000000"
    "01ffc9a700000000000000000000000000000000000000000000000000000000"
    "0000000000000000000000000000000000000000000000000000000000000011"
    "0000000000000000000000000000000000000000000000000000000000000000"
    "0000000000000000000000000000000000000000000000000000000000000060"
    "0000000000000000000000000000000000000000000000000000000000000001"
    "bf7e214f00000000000000000000000000000000000000000000000000000000"
    "0000000000000000000000000000000000000000000000000000000000000005"
    "deadbeef01000000000000000000000000000000000000000000000000000000"
)


class DiamondManifestTest(unittest.TestCase):
    def setUp(self):
        self.finalizer = load_finalizer()
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.candidate = self.directory / "operator-fee-router-diamond.candidate.json"
        self.destination = self.directory / "operator-fee-router-diamond.json"
        self.out = self.directory / "out"
        for name, contents in ARTIFACTS.items():
            path = self.out / f"{name}.sol" / f"{name}.json"
            path.parent.mkdir(parents=True)
            path.write_text(json.dumps(contents))
        for tool, source in (("cast", CAST), ("forge", FORGE)):
            (self.directory / tool).write_text(source)
            (self.directory / tool).chmod(0o700)
        self.write_candidate(CANDIDATE)

    def write_candidate(self, candidate):
        self.candidate.write_text(json.dumps(candidate))

    def creation_input(self, chain):
        released = {name: {"creation": bytes.fromhex(a["bytecode"]["object"][2:]), "methods": a["methodIdentifiers"]}
                    for name, a in ARTIFACTS.items()}
        return "0x" + self.finalizer.expected_creation_input(chain, released).hex()

    def run_command(self, scenario="success", receipt_format="flat", chain=CANDIDATE, args=None):
        return subprocess.run(
            ["python3", "-I", str(FINALIZER), *(args or (TX, str(self.candidate)))],
            env={**os.environ, "CAST_BIN": str(self.directory / "cast"), "FORGE_BIN": str(self.directory / "forge"),
                 "FAKE_OUT": str(self.out), "ROBINHOOD_MAINNET": "unused-test-endpoint", "SCENARIO": scenario,
                 "RECEIPT_FORMAT": receipt_format, "CANDIDATE": json.dumps(chain), "ARTIFACTS": json.dumps(ARTIFACTS),
                 "ALTERNATE_INIT": ALTERNATE_INIT, "CREATION_INPUT": self.creation_input(chain)},
            capture_output=True, text=True,
        )

    def run_before_finalize(self, scenario="success"):
        return self.run_command(scenario, args=("--before-finalize", str(self.destination)))

    def write_final_manifest(self):
        manifest = dict(CANDIDATE, deploymentReceipt={"transactionHash": TX, "blockNumber": "0x10",
                                                       "blockHash": "0x" + "77" * 32, "contractAddress": DIAMOND})
        text = json.dumps(manifest)
        self.destination.write_text(text)
        return text

    def assert_rejected(self, result, message=None):
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.destination.exists())
        if message:
            self.assertIn(message, result.stderr)

    def test_constructor_encoding_matches_the_abi(self):
        cuts = [(padded(0x10), 0, ["0x1f931c1c", "0x01ffc9a7"]), (padded(0x11), 0, ["0xbf7e214f"])]
        encoded = self.finalizer.encode_constructor(padded(0xa0), cuts, padded(0x1e), bytes.fromhex("deadbeef01"))
        self.assertEqual(encoded.hex(), CONSTRUCTOR_ENCODING)

    def test_success_records_receipt(self):
        for receipt_format in ("flat", "wrapped"):
            with self.subTest(receipt=receipt_format):
                self.destination.unlink(missing_ok=True)
                result = self.run_command(receipt_format=receipt_format)
                self.assertEqual(result.returncode, 0, result.stderr)
                manifest = json.loads(self.destination.read_text())
                self.assertEqual(manifest["deploymentReceipt"]["transactionHash"], TX)
                self.assertEqual(manifest["deploymentReceipt"]["contractAddress"], DIAMOND)
                self.assertNotIn("deploymentReceipt", json.loads(self.candidate.read_text()))

    def test_failed_checks_preserve_existing_manifest(self):
        original = '{"previous": "confirmed deployment"}'
        for scenario in ("rpc-error", "wrong-chain", "reverted", "pending", "wrong-address", "wrong-code",
                         "extra-facet", "wrong-selectors", "wrong-authority", "finalized", "wrong-fee-receiver",
                         "governance-changed", "call-tx", "wrong-input", "wrong-runtime"):
            with self.subTest(scenario=scenario):
                self.destination.write_text(original)
                result = self.run_command(scenario)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.destination.read_text(), original)
                self.assertNotIn("private endpoint", result.stderr)
                self.assertNotIn("unused-test-endpoint", result.stderr)
                self.assertEqual(list(self.directory.glob(".diamond-manifest-*")), [])

    def test_unsuccessful_envelope_is_rejected(self):
        result = self.run_command("failed-envelope", receipt_format="wrapped")
        self.assert_rejected(result, "Invalid or unsuccessful Cast JSON result")

    def test_malformed_candidates_create_no_manifest(self):
        broken = [
            {"chainId": 4663},
            dict(CANDIDATE, chainId=1),
            dict(CANDIDATE, feeReceiver="0x" + "00" * 20),
            dict(CANDIDATE, treasury="0x" + "00" * 20),
            dict(CANDIDATE, genesisRewardShareBps=10_001),
            dict(CANDIDATE, genesisRewardShareBps=True),
            {k: v for k, v in CANDIDATE.items() if k != "genesisRewardShareBps"},
            dict(CANDIDATE, diamondCodehash="0xc5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470"),
            dict(CANDIDATE, facets={k: v for k, v in CANDIDATE["facets"].items() if k != "OperatorFacet"}),
        ]
        for candidate in broken:
            with self.subTest(candidate=list(candidate)[:3]):
                self.write_candidate(candidate)
                self.assert_rejected(self.run_command())

    def test_initializer_must_be_the_one_the_diamond_ran(self):
        # A second copy of the initializer has the same code; only the creation input tells them apart.
        self.write_candidate(dict(CANDIDATE, init=ALTERNATE_INIT))
        self.assert_rejected(self.run_command(), "Diamond creation input differs")

    def test_initialization_values_must_be_the_ones_the_diamond_was_initialized_with(self):
        for key, value in (("feeReceiver", addr(0xc5)), ("treasury", addr(0xc6)), ("genesisRewardShareBps", 5000)):
            with self.subTest(key=key):
                chain = dict(CANDIDATE, **{key: value})
                self.write_candidate(chain)
                # The chain reports the candidate's value, but the mined input initialized another one.
                result = subprocess.run(
                    ["python3", "-I", str(FINALIZER), TX, str(self.candidate)],
                    env={**os.environ, "CAST_BIN": str(self.directory / "cast"),
                         "FORGE_BIN": str(self.directory / "forge"), "FAKE_OUT": str(self.out),
                         "ROBINHOOD_MAINNET": "unused-test-endpoint", "CANDIDATE": json.dumps(chain),
                         "ARTIFACTS": json.dumps(ARTIFACTS), "ALTERNATE_INIT": ALTERNATE_INIT,
                         "CREATION_INPUT": self.creation_input(CANDIDATE)},
                    capture_output=True, text=True,
                )
                self.assert_rejected(result, "Diamond creation input differs")

    def test_final_manifest_precedes_the_genesis_handoff(self):
        result = self.run_command("before-handoff")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self.destination.exists())

    def test_facet_records_must_match_their_release_artifacts(self):
        swapped = copy.deepcopy(CANDIDATE)
        facets = swapped["facets"]
        facets["OperatorFacet"], facets["RewardDepositFacet"] = facets["RewardDepositFacet"], facets["OperatorFacet"]
        self.write_candidate(swapped)
        # The chain agrees with the swapped records, so only the release artifacts expose the swap.
        self.assert_rejected(self.run_command(chain=swapped), "selectors differ from its release artifact")

    def test_runtime_code_must_match_its_release_artifact(self):
        self.assert_rejected(self.run_command("wrong-runtime"), "OperatorFacet runtime code differs")

    def test_before_finalize_accepts_the_release_build(self):
        # "upgraded": a reviewed cut moved OperatorFacet's selectors to a new copy of the same release code.
        # "governance-changed": the treasury and reward share are settings, not part of the release.
        for scenario in ("success", "upgraded", "governance-changed"):
            with self.subTest(scenario=scenario):
                original = self.write_final_manifest()
                result = self.run_before_finalize(scenario)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("matches the release build", result.stdout)
                self.assertEqual(self.destination.read_text(), original)

    def test_before_finalize_rejects_drift_from_the_release_build(self):
        cases = {
            "finalized": "finalization state mismatch",
            "extra-facet": "is not a release facet",
            "wrong-runtime": "is not a release facet, or duplicates one",
            "missing-facet": "Release facets not installed: RouterViewFacet",
            "dropped-selector": "OperatorFacet routes selectors other than its release artifact's",
            "misrouted": "OperatorFacet routing of",
            "wrong-diamond-code": "Diamond runtime code hash mismatch",
            "wrong-fee-receiver": "feeReceiver mismatch",
            "before-handoff": "Genesis consumer role mismatch",
            "consumer-moved": "Genesis consumer role mismatch",
            "distributor-moved": "Genesis distributor role mismatch",
            "wrong-chain": "chain ID mismatch",
            "rpc-error": "RPC command failed",
        }
        for scenario, message in cases.items():
            with self.subTest(scenario=scenario):
                original = self.write_final_manifest()
                result = self.run_before_finalize(scenario)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertNotIn("private endpoint", result.stderr)
                self.assertNotIn("unused-test-endpoint", result.stderr)
                self.assertEqual(self.destination.read_text(), original)

    def test_before_finalize_needs_the_final_manifest(self):
        self.destination.write_text(json.dumps(CANDIDATE))
        result = self.run_before_finalize()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Final manifest is incomplete or malformed", result.stderr)

    def test_before_finalize_needs_metadata_checked_artifacts(self):
        self.write_final_manifest()
        path = self.out / "OperatorFacet.sol" / "OperatorFacet.json"
        path.write_text(json.dumps(artifact(0x15, ARTIFACTS["OperatorFacet"]["methodIdentifiers"], metadata=False)))
        result = self.run_before_finalize()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("metadata check", result.stderr)

    def test_release_artifacts_need_a_metadata_hash(self):
        path = self.out / "OperatorFacet.sol" / "OperatorFacet.json"
        stripped = artifact(0x15, ARTIFACTS["OperatorFacet"]["methodIdentifiers"], metadata=False)
        path.write_text(json.dumps(stripped))
        self.assert_rejected(self.run_command(), "metadata check")


if __name__ == "__main__":
    unittest.main()
