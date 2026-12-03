#!/usr/bin/env python3
"""Publish the Router Diamond's final manifest only after the chain matches every candidate field.

Usage: python3 -I script/finalize-diamond-deployment.py DIAMOND_TX [CANDIDATE_JSON]

Load ROBINHOOD_MAINNET from the private RPC configuration first. RPC failures are reported without endpoint details,
and a failed check leaves any previous final manifest untouched.
"""

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

CHAIN_ID = "4663"
FACETS = (
    "DiamondCutFacet",
    "DiamondLoupeFacet",
    "GovernanceFacet",
    "RewardAssetFacet",
    "RewardDepositFacet",
    "OperatorFacet",
    "RouterViewFacet",
)
DEPENDENCIES = ("operatorCollection", "activationRegistry", "operatorVault", "staticsDiamond")
ZERO_ADDRESS = "0x" + "00" * 20
EMPTY_CODEHASHES = {"0x" + "00" * 32, "0xc5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470"}
MATURITY_DELAY = "21600"
ADDRESS = re.compile(r"^0x[0-9a-fA-F]{40}$")
HASH = re.compile(r"^0x[0-9a-fA-F]{64}$")
SELECTOR = re.compile(r"^0x[0-9a-fA-F]{8}$")
DEFAULT_CANDIDATE = Path(__file__).resolve().parents[1] / "deployments/4663/operator-fee-router-diamond.candidate.json"


class Failure(Exception):
    pass


def cast(*args):
    endpoint = os.environ.get("ROBINHOOD_MAINNET")
    if not endpoint:
        raise Failure("Load the private RPC configuration first")
    try:
        result = subprocess.run(
            [os.environ.get("CAST_BIN", "cast"), *args, "--rpc-url", endpoint],
            capture_output=True,
            text=True,
            timeout=120,
        )
    except (OSError, subprocess.TimeoutExpired):
        result = None
    if result is None or result.returncode != 0:
        raise Failure(f"RPC command failed: {args[0]} (endpoint details withheld)")
    return result.stdout.strip()


def cast_json(*args):
    """Accept legacy flat Cast JSON or a successful schema-version-1 envelope."""
    try:
        payload = json.loads(cast(*args, "--json"))
    except json.JSONDecodeError:
        payload = None
    envelope_keys = {"schema_version", "success", "errors", "warnings"}
    if isinstance(payload, dict) and envelope_keys & payload.keys():
        valid = (
            payload.get("schema_version") == 1
            and payload.get("success") is True
            and isinstance(payload.get("errors"), list)
            and not payload["errors"]
            and isinstance(payload.get("warnings"), list)
            and isinstance(payload.get("data"), dict)
        )
        payload = payload["data"] if valid else None
    if not isinstance(payload, dict):
        raise Failure(f"Invalid or unsuccessful Cast JSON result: {args[0]}")
    return payload


def call(address, signature, *params):
    # Cast may append a human-readable form, for example "21600 [2.16e4]".
    return cast("call", address, signature, *params).split(" [")[0].strip()


def parse_list(text):
    text = text.strip()
    if not (text.startswith("[") and text.endswith("]")):
        raise Failure("Unexpected list output from cast")
    inner = text[1:-1].strip()
    return [item.strip().lower() for item in inner.split(",")] if inner else []


def same(actual, expected, label):
    if str(actual).lower() != str(expected).lower():
        raise Failure(f"{label} mismatch")


def validate_candidate(candidate):
    def address(value):
        return isinstance(value, str) and ADDRESS.match(value) and value.lower() != ZERO_ADDRESS

    def codehash(value):
        return isinstance(value, str) and HASH.match(value) and value.lower() not in EMPTY_CODEHASHES

    facets = candidate.get("facets")
    valid = (
        candidate.get("chainId") == int(CHAIN_ID)
        and all(address(candidate.get(key)) for key in ("diamond", "init", "authority", *DEPENDENCIES))
        and codehash(candidate.get("diamondCodehash"))
        and codehash(candidate.get("initCodehash"))
        and isinstance(facets, dict)
        and set(facets) == set(FACETS)
        and all(
            isinstance(facets[name], dict)
            and address(facets[name].get("address"))
            and codehash(facets[name].get("codehash"))
            and isinstance(facets[name].get("selectors"), list)
            and facets[name]["selectors"]
            and all(isinstance(s, str) and SELECTOR.match(s) for s in facets[name]["selectors"])
            for name in FACETS
        )
    )
    if not valid:
        raise Failure("Candidate manifest is incomplete or malformed")


def verify(candidate, transaction):
    same(cast("chain-id"), CHAIN_ID, "chain ID")
    receipt = cast_json("receipt", transaction)
    same(receipt.get("transactionHash"), transaction, "transaction hash")
    if str(receipt.get("status")).lower() not in ("0x1", "1", "true"):
        raise Failure("Diamond deployment transaction did not succeed")
    if receipt.get("blockNumber") in (None, ""):
        raise Failure("Diamond deployment transaction is not confirmed")
    same(receipt.get("contractAddress"), candidate["diamond"], "deployed Diamond address")

    contracts = [("Diamond", candidate["diamond"], candidate["diamondCodehash"])]
    contracts.append(("initializer", candidate["init"], candidate["initCodehash"]))
    contracts += [(name, candidate["facets"][name]["address"], candidate["facets"][name]["codehash"]) for name in FACETS]
    for label, address, codehash in contracts:
        same(cast("codehash", address), codehash, f"{label} runtime code hash")

    diamond = candidate["diamond"]
    installed = parse_list(call(diamond, "facetAddresses()(address[])"))
    expected = sorted(candidate["facets"][name]["address"].lower() for name in FACETS)
    if sorted(installed) != expected:
        raise Failure("installed facet set mismatch")
    for name in FACETS:
        facet = candidate["facets"][name]
        selectors = parse_list(call(diamond, "facetFunctionSelectors(address)(bytes4[])", facet["address"]))
        if selectors != [s.lower() for s in facet["selectors"]]:
            raise Failure(f"{name} selector mismatch")

    same(call(diamond, "authority()(address)"), candidate["authority"], "authority")
    same(call(diamond, "pendingAuthority()(address)"), ZERO_ADDRESS, "pending authority")
    same(call(diamond, "finalized()(bool)"), "false", "finalization state")
    same(call(diamond, "maturityDelay()(uint64)"), MATURITY_DELAY, "maturity delay")
    for key in DEPENDENCIES:
        same(call(diamond, f"{key}()(address)"), candidate[key], key)
    # A router that cannot take registrations never gets weight, so every deposit would revert.
    same(call(diamond, "transferTrackingAvailable()(bool)"), "true", "transfer tracking availability")
    return {
        "transactionHash": transaction,
        "blockNumber": receipt["blockNumber"],
        "blockHash": receipt.get("blockHash"),
        "contractAddress": receipt["contractAddress"],
    }


def main(argv):
    if len(argv) not in (2, 3):
        print(f"Usage: {argv[0]} DIAMOND_TX [CANDIDATE_JSON]", file=sys.stderr)
        return 1
    candidate_path = Path(argv[2]) if len(argv) == 3 else DEFAULT_CANDIDATE
    destination = candidate_path.parent / "operator-fee-router-diamond.json"
    try:
        # Freeze the candidate used by every check.
        try:
            candidate = json.loads(candidate_path.read_text())
        except (OSError, json.JSONDecodeError):
            raise Failure("Candidate manifest is unreadable")
        if not isinstance(candidate, dict):
            raise Failure("Candidate manifest is incomplete or malformed")
        validate_candidate(candidate)
        manifest = dict(candidate, deploymentReceipt=verify(candidate, argv[1]))
    except Failure as failure:
        print(failure, file=sys.stderr)
        return 1

    handle, temporary = tempfile.mkstemp(prefix=".diamond-manifest-", dir=destination.parent)
    try:
        with os.fdopen(handle, "w") as output:
            json.dump(manifest, output, indent=2)
            output.write("\n")
        os.replace(temporary, destination)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)
    print(f"Wrote {destination.name}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
