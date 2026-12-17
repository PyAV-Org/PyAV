#!/usr/bin/env bash
# Generate the Cython sources from the Nim ones, with NimToCy: av/**/*.nim and
# include/*.nim become generated/av/**/*.py + .pxd and generated/include/*.pxd,
# which setup.py compiles. Beside each .py goes the .c that NimToCy's own
# backend compiles it to, for Python 3.15's free-threaded stable ABI (abi3t),
# which setup.py builds instead from 3.15 on. Nothing generated goes beside the
# sources. Run from anywhere. Without NIMTOCY set to a nimtocy binary, it
# builds the one CI pins (scripts/build-nimtocy.sh).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.."; pwd)"
NIMTOCY="${NIMTOCY:-$("$ROOT/scripts/build-nimtocy.sh")}"
OUT="generated"
if ! command -v "$NIMTOCY" >/dev/null; then
    echo "nimtocy not found: $NIMTOCY" >&2
    exit 1
fi
cd "$ROOT"
# The directives are the ones setup.py gives Cython.
"$NIMTOCY" -p:"$ROOT" -p:"$ROOT/include" --outdir:"$OUT" \
    --c -I:"$OUT/include" \
    --directive:c_string_type=str --directive:c_string_encoding=utf8 \
    av include >/dev/null
