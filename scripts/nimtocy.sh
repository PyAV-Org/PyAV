#!/usr/bin/env bash
# Generate the C sources from the Nim ones, with NimToCy: av/**/*.nim become
# generated/av/**/*.c, which setup.py compiles for every Python it supports.
# Nothing generated goes beside the sources. Run from anywhere. Without NIMTOCY set to a nimtocy binary, it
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
# A C string is a str to Python, in UTF-8.
"$NIMTOCY" -p:"$ROOT" -p:"$ROOT/include" --outdir:"$OUT" \
    --directive:c_string_type=str --directive:c_string_encoding=utf8 \
    av include >/dev/null
