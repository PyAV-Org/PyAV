#!/usr/bin/env bash
# Build nimext at the commit CI pins (NIMEXT_REF in
# .github/actions/generate/action.yml) in .nimext/, and print the binary's
# path. A build already at that commit is reused.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.."; pwd)"
ref="$(sed -n 's/^ *NIMEXT_REF: *//p' "$ROOT/.github/actions/generate/action.yml")"
src="$ROOT/.nimext"
if [ ! -d "$src/.git" ]; then
    git clone --quiet https://github.com/PyAV-Org/nimext.git "$src" >&2
fi
if [ "$(git -C "$src" rev-parse HEAD)" != "$ref" ] || [ ! -x "$src/nimext" ]; then
    git -C "$src" cat-file -e "$ref^{commit}" 2>/dev/null || git -C "$src" fetch --quiet origin >&2
    git -C "$src" checkout --quiet "$ref"
    (cd "$src" && nim c -d:danger --hints:off -o:nimext src/nimext.nim) >&2
fi
echo "$src/nimext"
