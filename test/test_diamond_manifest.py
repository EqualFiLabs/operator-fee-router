"""Exercise the Router Diamond manifest finalizer without signing or network access."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
TX = "0x" + "44" * 32
DIAMOND = "0x" + "d1" * 20
FACETS = ["DiamondCutFacet", "DiamondLoupeFacet", "GovernanceFacet", "RewardAssetFacet", "RewardDepositFacet",
          "OperatorFacet", "RouterViewFacet"]


def addr(n):
    return "0x" + f"{n:02x}" * 20


def code(n):
    return "0x" + f"{n:02x}" * 32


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
    "staticsDiamond": addr(0xc3),
    "facets": {name: {"address": addr(0x10 + i), "codehash": code(0x10 + i),
                      "selectors": [f"0x{i:02x}00000{j}" for j in range(2)]} for i, name in enumerate(FACETS)},
}

CAST = r'''#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]
mode = os.environ.get("SCENARIO", "success")
candidate = json.loads(os.environ["CANDIDATE"])
facets = candidate["facets"]
if mode == "rpc-error":
    print("private endpoint failure", file=sys.stderr); sys.exit(1)
if a[0] == "chain-id":
    print(1 if mode == "wrong-chain" else 4663)
elif a[0] == "receipt":
    payload = {"transactionHash": a[1], "status": "0x0" if mode == "reverted" else "0x1",
               "blockNumber": None if mode == "pending" else "0x10", "blockHash": "0x" + "77" * 32,
               "contractAddress": "0x" + "99" * 20 if mode == "wrong-address" else candidate["diamond"]}
    if os.environ.get("RECEIPT_FORMAT") == "wrapped":
        payload = {"schema_version": 1, "success": mode != "failed-envelope", "data": payload, "errors": [],
                   "warnings": []}
    print(json.dumps(payload))
elif a[0] == "codehash":
    hashes = {candidate["diamond"]: candidate["diamondCodehash"], candidate["init"]: candidate["initCodehash"]}
    hashes.update({f["address"]: f["codehash"] for f in facets.values()})
    value = hashes.get(a[1], "0x" + "00" * 32)
    if mode == "wrong-code" and a[1] == facets["OperatorFacet"]["address"]: value = "0x" + "ee" * 32
    print(value)
elif a[0] == "call":
    signature = a[2]
    if signature == "facetAddresses()(address[])":
        values = [f["address"] for f in facets.values()]
        if mode == "extra-facet": values.append("0x" + "ab" * 20)
        print("[" + ", ".join(values) + "]")
    elif signature == "facetFunctionSelectors(address)(bytes4[])":
        selectors = next(f["selectors"] for f in facets.values() if f["address"].lower() == a[3].lower())
        if mode == "wrong-selectors": selectors = list(reversed(selectors))
        print("[" + ", ".join(selectors) + "]")
    elif signature == "authority()(address)": print("0x" + "bb" * 20 if mode == "wrong-authority" else candidate["authority"])
    elif signature == "pendingAuthority()(address)": print("0x" + "00" * 20)
    elif signature == "finalized()(bool)": print("true" if mode == "finalized" else "false")
    elif signature == "maturityDelay()(uint64)": print("21600 [2.16e4]")
    elif signature == "staticsDiamond()(address)": print("0x" + "cc" * 20 if mode == "wrong-statics" else candidate["staticsDiamond"])
    elif signature == "transferTrackingAvailable()(bool)": print("false" if mode == "tracking-unavailable" else "true")
    else: print(candidate[signature.split("(")[0]])
else:
    sys.exit(2)
'''


class DiamondManifestTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.candidate = self.directory / "operator-fee-router-diamond.candidate.json"
        self.destination = self.directory / "operator-fee-router-diamond.json"
        self.cast = self.directory / "cast"
        self.cast.write_text(CAST)
        self.cast.chmod(0o700)
        self.write_candidate(CANDIDATE)

    def write_candidate(self, candidate):
        self.candidate.write_text(json.dumps(candidate))

    def run_command(self, scenario="success", receipt_format="flat"):
        return subprocess.run(
            ["python3", "-I", str(ROOT / "script/finalize-diamond-deployment.py"), TX, str(self.candidate)],
            env={**os.environ, "CAST_BIN": str(self.cast), "ROBINHOOD_MAINNET": "unused-test-endpoint",
                 "SCENARIO": scenario, "RECEIPT_FORMAT": receipt_format, "CANDIDATE": json.dumps(CANDIDATE)},
            capture_output=True, text=True,
        )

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
                         "extra-facet", "wrong-selectors", "wrong-authority", "finalized", "wrong-statics",
                         "tracking-unavailable"):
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
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Invalid or unsuccessful Cast JSON result", result.stderr)
        self.assertFalse(self.destination.exists())

    def test_malformed_candidates_create_no_manifest(self):
        broken = [
            {"chainId": 4663},
            dict(CANDIDATE, chainId=1),
            dict(CANDIDATE, staticsDiamond="0x" + "00" * 20),
            dict(CANDIDATE, diamondCodehash="0xc5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470"),
            dict(CANDIDATE, facets={k: v for k, v in CANDIDATE["facets"].items() if k != "OperatorFacet"}),
        ]
        for candidate in broken:
            with self.subTest(candidate=list(candidate)[:3]):
                self.write_candidate(candidate)
                self.assertNotEqual(self.run_command().returncode, 0)
                self.assertFalse(self.destination.exists())


if __name__ == "__main__":
    unittest.main()
