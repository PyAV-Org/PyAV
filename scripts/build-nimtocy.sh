#!/usr/bin/env bash
# Build NimToCy at the commit CI pins (NIMTOCY_REF in
# .github/actions/generate/action.yml) in .nimtocy/, and print the binary's
# path. A build already at that commit is reused. Needs nim and nimble.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.."; pwd)"
ref="$(sed -n 's/^ *NIMTOCY_REF: *//p' "$ROOT/.github/actions/generate/action.yml")"
src="$ROOT/.nimtocy"
if [ ! -d "$src/.git" ]; then
    git clone --quiet https://github.com/PyAV-Org/NimToCy.git "$src" >&2
fi
if [ "$(git -C "$src" rev-parse HEAD)" != "$ref" ] || [ ! -x "$src/nimtocy" ]; then
    git -C "$src" cat-file -e "$ref^{commit}" 2>/dev/null || git -C "$src" fetch --quiet origin >&2
    git -C "$src" checkout --quiet "$ref"
    (cd "$src" && nimble build -y) >&2
fi
echo "$src/nimtocy"
