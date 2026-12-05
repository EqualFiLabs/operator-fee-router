#!/usr/bin/env bash
# Runs the Router Diamond's adversarial fork rehearsal. Load the private RPC configuration in this shell first.
set -euo pipefail
cd "$(dirname "$0")/../.."
exec python3 -I scripts/diamond-rehearsal/rehearse.py run "$@"
