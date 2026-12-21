#!/usr/bin/env bash
# Generate the C sources from the Nim ones, with nimext: av/**/*.nim become
# generated/av/**/*.c, which setup.py compiles for every Python it supports.
# Nothing generated goes beside the sources. Run from anywhere. Without NIMEXT set to a nimext binary, it
# builds the one CI pins (scripts/build-nimext.sh).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.."; pwd)"
NIMEXT="${NIMEXT:-$("$ROOT/scripts/build-nimext.sh")}"
OUT="generated"
if ! command -v "$NIMEXT" >/dev/null; then
    echo "nimext not found: $NIMEXT" >&2
    exit 1
fi
cd "$ROOT"
# A C string is a str to Python, in UTF-8.
"$NIMEXT" -p:"$ROOT" -p:"$ROOT/include" --outdir:"$OUT" \
    --directive:c_string_type=str --directive:c_string_encoding=utf8 \
    av include >/dev/null
