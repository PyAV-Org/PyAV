#!/usr/bin/env bash
# Generate the Cython sources from the Nim ones, with NimToCy: av/**/*.nim and
# include/*.nim become generated/av/**/*.py + .pxd and generated/include/*.pxd,
# which setup.py compiles. Nothing generated goes beside the sources. Run from
# anywhere; set NIMTOCY to the nimtocy binary when it is not on PATH.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.."; pwd)"
NIMTOCY="${NIMTOCY:-nimtocy}"
OUT="generated"
if ! command -v "$NIMTOCY" >/dev/null; then
    echo "nimtocy not found: put it on PATH or set NIMTOCY" >&2
    exit 1
fi
cd "$ROOT"
status=0
for f in $(find av include -name '*.nim' | sort); do
    "$NIMTOCY" -p:"$ROOT" -p:"$ROOT/include" --outdir:"$OUT/$(dirname "$f")" "$f" >/dev/null \
        || { echo "nimtocy failed: $f" >&2; status=1; }
done
exit $status
