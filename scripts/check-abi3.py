"""Run abi3audit on a wheel, allowing PEP 793's PyModExport_ entry points.

abi3audit allows a module's PyInit_ function, but not the PyModExport_
function an abi3t module is found by instead. Any other violation fails.
"""

import json
import subprocess
import sys

(wheel,) = sys.argv[1:]
run = subprocess.run(
    ["abi3audit", "--report", wheel], capture_output=True, text=True, check=False
)
sys.stderr.write(run.stderr)
try:
    report = json.loads(run.stdout)
except json.JSONDecodeError:
    sys.stdout.write(run.stdout)
    sys.exit(run.returncode or 1)

failed = False
for spec in report["specs"].values():
    for so in spec.get("wheel", []):
        result = so["result"]
        symbols = [
            s for s in result["non_abi3_symbols"] if not s.startswith("PyModExport_")
        ]
        if symbols or result["future_abi3_objects"]:
            failed = True
        print(
            f"{so['name']}: baseline {result['baseline']}, computed"
            f" {result['computed']}, non-abi3 symbols {symbols},"
            f" future abi3 objects {result['future_abi3_objects']}"
        )
sys.exit(1 if failed else 0)
