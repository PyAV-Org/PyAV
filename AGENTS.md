# Dev Workflow

Run `source ./scripts/activate.sh` if not in virtualenv

# 1. Make changes

# 2. Build

make

# 3. Test

make test # All tests
python -m pytest tests/some_file.py # Individual file
python -m pytest -k "substring"

# 4. Lint before committing

make lint

# Gotchas

- Uses Cython so look out for UB

# Naming in the Nim sources

- A private field is `itsName` (`itsTimeBase`, `itsHWDevice`), not a backticked
  `` `_ name` ``: Nim names can't start with `_`, and `its` says the value is the
  object's own.
- A private proc that Python can't see (a plain `proc`, a cfunc) is camelCase
  (`muxPacket`), not `` `_ name` ``. Nim ignores case and underscores after the first
  letter, so pick a distinct name where the public one exists (`_reformat` beside
  `reformat` became `reformatFrame`).
- A private name that Python can see (a `{.def.}` proc or method, a class, a
  module-level `let`) keeps its leading underscore with `` `_ name` ``
  (`` `_ check_crop` ``, `` `_ thread_local` ``), so it doesn't look public.
- The wrapped C pointer of a class is `raw* {.exportc: "ptr".}`: Nim code writes
  `self.raw`, and the generated `.pxd` keeps PyAV's `ptr` for code that cimports it.
