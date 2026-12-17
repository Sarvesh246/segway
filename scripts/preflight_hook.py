#!/usr/bin/env python3
"""Antigravity PostToolUse adapter for preflight_check.py.

Antigravity ignores a hook whose stdout is not JSON or whose exit code is not 0,
so run the check from the repo root and hand any failures back as the tool result.
"""

import json
import pathlib
import subprocess
import sys

root = pathlib.Path(__file__).resolve().parent.parent
try:
    payload = json.load(sys.stdin)
except ValueError:
    payload = {}

check = subprocess.run(
    [sys.executable, str(root / "scripts" / "preflight_check.py")],
    cwd=root,
    capture_output=True,
    text=True,
)
reply = {}
if check.returncode != 0:
    report = (check.stdout + check.stderr).strip()
    reply["overwriteResult"] = (
        f"{payload.get('result', '')}\n\nPREFLIGHT FAILED, fix before continuing:\n{report}"
    )
print(json.dumps(reply))
