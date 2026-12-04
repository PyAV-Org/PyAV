"""Fail if any .pxd file has a comment.

A .pxd only declares; what a field or function is for is explained where it is
defined or used, in the .py. Text inside strings, such as the C code of a
`cdef extern from *` block, is not a comment.
"""

import io
import sys
import tokenize
from pathlib import Path

found = False
for root in sys.argv[1:]:
    for path in sorted(Path(root).rglob("*.pxd")):
        text = path.read_text()
        for tok in tokenize.generate_tokens(io.StringIO(text).readline):
            if tok.type == tokenize.COMMENT:
                print(f"{path}:{tok.start[0]}: comment in a .pxd: {tok.string}")
                found = True

sys.exit(1 if found else 0)
