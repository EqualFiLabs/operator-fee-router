#!/usr/bin/env python3
"""Publish the Router Diamond's final manifest only after the chain matches every candidate field.

Usage: python3 -I script/finalize-diamond-deployment.py DIAMOND_TX [CANDIDATE_JSON]
       python3 -I script/finalize-diamond-deployment.py --before-finalize [MANIFEST_JSON]

Run from the release checkout after `forge build` and `scripts/check-metadata.sh`. The finalizer reads the release
artifacts from forge's configured output directory and requires:

- every deployed contract's runtime code to equal its metadata-checked release artifact, by name;
- each facet's recorded selectors to be exactly its artifact's ABI;
- the Diamond's creation transaction input to equal the Diamond's release creation code followed by the constructor
  arguments rebuilt from the candidate (authority, cuts, initializer and initializer calldata).

`--before-finalize` writes nothing. Run it before `finalize()` executes: it requires every installed facet's runtime
code to equal a distinct release facet, every release facet to be installed, the loupe to route exactly each facet's
release selectors to it, the fixed dependencies to match the final manifest, and the router to hold both Genesis roles
(activation-registry consumer and fee-receiver distributor). Facets are matched by code, not address, so a reviewed
pre-finalization upgrade passes when the checkout is that upgrade's release. The treasury and reward share are
governance settings, so they are checked only when the final manifest is written.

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
    "GenesisFacet",
)
# Fixed at initialization: no function changes them.
DEPENDENCIES = ("operatorCollection", "activationRegistry", "operatorVault", "feeReceiver")
# Initial governance settings: candidate key and the view that reports it.
SETTINGS = (("treasury", "genesisTreasury()(address)"), ("genesisRewardShareBps", "genesisRewardShareBps()(uint16)"))
BPS = 10_000
ZERO_ADDRESS = "0x" + "00" * 20
EMPTY_CODEHASHES = {"0x" + "00" * 32, "0xc5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470"}
MATURITY_DELAY = "21600"
ADDRESS = re.compile(r"^0x[0-9a-fA-F]{40}$")
HASH = re.compile(r"^0x[0-9a-fA-F]{64}$")
SELECTOR = re.compile(r"^0x[0-9a-fA-F]{8}$")
ROOT = Path(__file__).resolve().parents[1]
DEFAULT_CANDIDATE = ROOT / "deployments/4663/operator-fee-router-diamond.candidate.json"
FINAL_MANIFEST = "operator-fee-router-diamond.json"
BEFORE_FINALIZE = "--before-finalize"
METADATA_CHECK = ROOT / "scripts/check-metadata.sh"
DIAMOND_ARTIFACT = "OperatorFeeRouterDiamond"
INIT_ARTIFACT = "OperatorFeeRouterInit"
INITIALIZE_SIGNATURE = "initialize((address,address,address,uint16))"
FACET_CUT_ADD = 0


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


def release_artifacts():
    """Load the ten release artifacts from forge's configured output directory and check their metadata hashes."""
    try:
        result = subprocess.run(
            [os.environ.get("FORGE_BIN", "forge"), "config", "--json"],
            capture_output=True,
            text=True,
            timeout=120,
            cwd=ROOT,
        )
        out = Path(json.loads(result.stdout)["out"]) if result.returncode == 0 else None
    except (OSError, subprocess.TimeoutExpired, json.JSONDecodeError, KeyError, TypeError):
        out = None
    if out is None:
        raise Failure("Could not resolve forge's output directory")
    if not out.is_absolute():
        out = ROOT / out

    names = (DIAMOND_ARTIFACT, INIT_ARTIFACT, *FACETS)
    paths = {name: out / f"{name}.sol" / f"{name}.json" for name in names}
    check = subprocess.run(
        ["bash", str(METADATA_CHECK), *map(str, paths.values())], capture_output=True, text=True, timeout=120
    )
    if check.returncode != 0:
        raise Failure("Release artifacts failed the metadata check; rebuild with the release settings")

    artifacts = {}
    for name, path in paths.items():
        try:
            artifact = json.loads(path.read_text())
            artifacts[name] = {
                "creation": hex_bytes(artifact["bytecode"]["object"]),
                "runtime": hex_bytes(artifact["deployedBytecode"]["object"]),
                "methods": artifact["methodIdentifiers"],
            }
            linked = artifact["bytecode"].get("linkReferences") or artifact["deployedBytecode"].get("linkReferences")
        except (OSError, json.JSONDecodeError, KeyError, TypeError, ValueError):
            raise Failure(f"{name} release artifact is unreadable")
        if linked:
            raise Failure(f"{name} release artifact needs linking")
    return artifacts


def hex_bytes(value):
    if not isinstance(value, str) or not re.fullmatch(r"0x(?:[0-9a-fA-F]{2})*", value):
        raise ValueError("not hex")
    return bytes.fromhex(value[2:])


def word(value):
    return value.to_bytes(32, "big")


def address_word(address):
    return word(int(address, 16))


def dynamic_bytes(data):
    return word(len(data)) + data + b"\0" * (-len(data) % 32)


def encode_constructor(authority, cuts, init, init_calldata):
    """ABI-encode (address, (address,uint8,bytes4[])[], address, bytes), the Diamond constructor's arguments."""
    encoded_cuts = []
    for facet, action, selectors in cuts:
        selector_words = b"".join(bytes.fromhex(selector[2:]).ljust(32, b"\0") for selector in selectors)
        encoded_cuts.append(address_word(facet) + word(action) + word(96) + word(len(selectors)) + selector_words)
    offsets = []
    position = 32 * len(encoded_cuts)
    for encoded in encoded_cuts:
        offsets.append(word(position))
        position += len(encoded)
    cuts_tail = word(len(encoded_cuts)) + b"".join(offsets) + b"".join(encoded_cuts)
    head_size = 32 * 4
    return (
        address_word(authority)
        + word(head_size)
        + address_word(init)
        + word(head_size + len(cuts_tail))
        + cuts_tail
        + dynamic_bytes(init_calldata)
    )


def expected_creation_input(candidate, artifacts):
    initialize = artifacts[INIT_ARTIFACT]["methods"].get(INITIALIZE_SIGNATURE)
    if not isinstance(initialize, str) or not re.fullmatch(r"[0-9a-fA-F]{8}", initialize):
        raise Failure("Initializer artifact lacks initialize")
    # InitParams(operatorCollection, feeReceiver, treasury, genesisRewardShareBps); the rest is read from those.
    init_calldata = (
        bytes.fromhex(initialize)
        + address_word(candidate["operatorCollection"])
        + address_word(candidate["feeReceiver"])
        + address_word(candidate["treasury"])
        + word(candidate["genesisRewardShareBps"])
    )
    cuts = [(candidate["facets"][name]["address"], FACET_CUT_ADD, candidate["facets"][name]["selectors"])
            for name in FACETS]
    arguments = encode_constructor(candidate["authority"], cuts, candidate["init"], init_calldata)
    return artifacts[DIAMOND_ARTIFACT]["creation"] + arguments


def validate_candidate(candidate):
    def address(value):
        return isinstance(value, str) and ADDRESS.match(value) and value.lower() != ZERO_ADDRESS

    def codehash(value):
        return isinstance(value, str) and HASH.match(value) and value.lower() not in EMPTY_CODEHASHES

    facets = candidate.get("facets")
    valid = (
        candidate.get("chainId") == int(CHAIN_ID)
        and all(address(candidate.get(key)) for key in ("diamond", "init", "authority", "treasury", *DEPENDENCIES))
        and type(candidate.get("genesisRewardShareBps")) is int
        and 0 <= candidate["genesisRewardShareBps"] <= BPS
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


def verify(candidate, transaction, artifacts):
    for name in FACETS:
        recorded = [selector.lower() for selector in candidate["facets"][name]["selectors"]]
        released = sorted("0x" + selector.lower() for selector in artifacts[name]["methods"].values())
        if sorted(recorded) != released or len(set(recorded)) != len(recorded):
            raise Failure(f"{name} selectors differ from its release artifact")

    same(cast("chain-id"), CHAIN_ID, "chain ID")
    receipt = cast_json("receipt", transaction)
    same(receipt.get("transactionHash"), transaction, "transaction hash")
    if str(receipt.get("status")).lower() not in ("0x1", "1", "true"):
        raise Failure("Diamond deployment transaction did not succeed")
    if receipt.get("blockNumber") in (None, ""):
        raise Failure("Diamond deployment transaction is not confirmed")
    same(receipt.get("contractAddress"), candidate["diamond"], "deployed Diamond address")

    creation = cast_json("tx", transaction)
    if creation.get("to") not in (None, ""):
        raise Failure("Diamond deployment transaction is not a contract creation")
    try:
        mined_input = hex_bytes(creation.get("input"))
    except ValueError:
        raise Failure("Diamond deployment transaction input is unreadable")
    if mined_input != expected_creation_input(candidate, artifacts):
        raise Failure("Diamond creation input differs from the release build and candidate")

    contracts = [("Diamond", DIAMOND_ARTIFACT, candidate["diamond"], candidate["diamondCodehash"])]
    contracts.append(("initializer", INIT_ARTIFACT, candidate["init"], candidate["initCodehash"]))
    contracts += [
        (name, name, candidate["facets"][name]["address"], candidate["facets"][name]["codehash"]) for name in FACETS
    ]
    for label, artifact, address, codehash in contracts:
        same(cast("codehash", address), codehash, f"{label} runtime code hash")
        try:
            deployed = hex_bytes(cast("code", address))
        except ValueError:
            raise Failure(f"{label} runtime code is unreadable")
        if deployed != artifacts[artifact]["runtime"]:
            raise Failure(f"{label} runtime code differs from its release artifact")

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
    for key, view in SETTINGS:
        same(call(diamond, view), candidate[key], key)
    # The Genesis roles move to the router only after this record exists and every contract is verified, so they are
    # checked before finalization instead.
    return {
        "transactionHash": transaction,
        "blockNumber": receipt["blockNumber"],
        "blockHash": receipt.get("blockHash"),
        "contractAddress": receipt["contractAddress"],
    }


def verify_before_finalize(manifest, artifacts):
    """Require the live Diamond to be exactly the release build, so that `finalize()` freezes audited code."""
    diamond = manifest["diamond"]
    same(cast("chain-id"), CHAIN_ID, "chain ID")
    # The Diamond itself cannot change after deployment; this binds the check to the recorded deployment.
    same(cast("codehash", diamond), manifest["diamondCodehash"], "Diamond runtime code hash")
    same(call(diamond, "finalized()(bool)"), "false", "finalization state")

    installed = parse_list(call(diamond, "facetAddresses()(address[])"))
    unmatched = set(FACETS)
    for facet in installed:
        try:
            deployed = hex_bytes(cast("code", facet))
        except ValueError:
            raise Failure(f"Facet {facet} runtime code is unreadable")
        name = next((n for n in sorted(unmatched) if artifacts[n]["runtime"] == deployed), None)
        if name is None:
            raise Failure(f"Installed facet {facet} is not a release facet, or duplicates one")
        unmatched.remove(name)
        selectors = parse_list(call(diamond, "facetFunctionSelectors(address)(bytes4[])", facet))
        released = sorted("0x" + selector.lower() for selector in artifacts[name]["methods"].values())
        if sorted(selectors) != released:
            raise Failure(f"{name} routes selectors other than its release artifact's")
        for selector in selectors:
            same(call(diamond, "facetAddress(bytes4)(address)", selector), facet, f"{name} routing of {selector}")
    if unmatched:
        raise Failure("Release facets not installed: " + ", ".join(sorted(unmatched)))

    for key in DEPENDENCIES:
        same(call(diamond, f"{key}()(address)"), manifest[key], key)
    # Freeze only code that is already serving the live Genesis system.
    same(call(diamond, "transferTrackingAvailable()(bool)"), "true", "Genesis consumer role")
    same(call(diamond, "genesisRecoveryReady()(bool)"), "true", "Genesis distributor role")


def check_before_finalize(manifest_path):
    try:
        try:
            manifest = json.loads(manifest_path.read_text())
        except (OSError, json.JSONDecodeError):
            raise Failure("Final manifest is unreadable")
        if not isinstance(manifest, dict) or not isinstance(manifest.get("deploymentReceipt"), dict):
            raise Failure("Final manifest is incomplete or malformed")
        validate_candidate(manifest)
        verify_before_finalize(manifest, release_artifacts())
    except Failure as failure:
        print(failure, file=sys.stderr)
        return 1
    print("The live Diamond matches the release build")
    return 0


def main(argv):
    if len(argv) in (2, 3) and argv[1] == BEFORE_FINALIZE:
        default = DEFAULT_CANDIDATE.parent / FINAL_MANIFEST
        return check_before_finalize(Path(argv[2]) if len(argv) == 3 else default)
    if len(argv) not in (2, 3):
        print(f"Usage: {argv[0]} DIAMOND_TX [CANDIDATE_JSON]", file=sys.stderr)
        print(f"       {argv[0]} {BEFORE_FINALIZE} [MANIFEST_JSON]", file=sys.stderr)
        return 1
    candidate_path = Path(argv[2]) if len(argv) == 3 else DEFAULT_CANDIDATE
    destination = candidate_path.parent / FINAL_MANIFEST
    try:
        # Freeze the candidate used by every check.
        try:
            candidate = json.loads(candidate_path.read_text())
        except (OSError, json.JSONDecodeError):
            raise Failure("Candidate manifest is unreadable")
        if not isinstance(candidate, dict):
            raise Failure("Candidate manifest is incomplete or malformed")
        validate_candidate(candidate)
        artifacts = release_artifacts()
        manifest = dict(candidate, deploymentReceipt=verify(candidate, argv[1], artifacts))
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
