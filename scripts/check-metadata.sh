#!/usr/bin/env bash
# Fails unless every Router Diamond release artifact embeds an IPFS metadata hash in its CBOR trailer.
# Run after `forge build`. Pass artifact paths to check others; defaults to the Diamond release set in forge's configured
# output directory, so a profile, FOUNDRY_OUT or foundry.toml change is checked where the build actually went.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [[ "$#" -eq 0 ]]; then
  OUT="$("${FORGE_BIN:-forge}" config --json | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["out"])')"
  set --
  for name in OperatorFeeRouterDiamond OperatorFeeRouterInit DiamondCutFacet DiamondLoupeFacet GovernanceFacet \
    RewardAssetFacet RewardDepositFacet OperatorFacet RouterViewFacet GenesisFacet; do
    set -- "$@" "$OUT/$name.sol/$name.json"
  done
fi

python3 -I - "$@" <<'PY'
import json
import sys

# CBOR map(2) { "ipfs": bytes(34) ... } followed by "solc": bytes(3).
IPFS_PREFIX = bytes.fromhex("a264697066735822")
SOLC_KEY = bytes.fromhex("64736f6c6343")

failures = []
for path in sys.argv[1:]:
    try:
        with open(path) as handle:
            artifact = json.load(handle)
    except OSError as error:
        failures.append(f"{path}: {error.strerror}")
        continue
    settings = artifact.get("metadata", {}).get("settings", {}).get("metadata", {})
    if settings.get("bytecodeHash", "ipfs") != "ipfs" or settings.get("appendCBOR", True) is not True:
        failures.append(f"{path}: compiled with metadata settings {settings}")
        continue
    for field in ("bytecode", "deployedBytecode"):
        code = bytes.fromhex(artifact[field]["object"].removeprefix("0x"))
        if len(code) < 2:
            failures.append(f"{path}: empty {field}")
            continue
        length = int.from_bytes(code[-2:], "big")
        trailer = code[-2 - length : -2]
        if length != 51 or not trailer.startswith(IPFS_PREFIX) or SOLC_KEY not in trailer:
            failures.append(f"{path}: {field} lacks an IPFS metadata trailer")

if failures:
    print("\n".join(failures), file=sys.stderr)
    sys.exit(1)
print(f"{len(sys.argv) - 1} artifacts carry an IPFS metadata hash")
PY
