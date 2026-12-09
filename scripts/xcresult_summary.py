#!/usr/bin/env python3
"""Prints what an .xcresult bundle says about a test run: totals, then every failed and skipped
test with its messages. CI runs it after `xcodebuild test`, pass or fail, so the log and the job
summary say what failed or skipped without downloading the bundle (GOTCHAS #181, #184).

    scripts/xcresult_summary.py build-tests/SwashiOSTests.xcresult [--markdown >> "$GITHUB_STEP_SUMMARY"]

Always exits 0: the test step's own exit status decides whether the job fails.
"""

import json
import os
import subprocess
import sys


def xcresult(kind, path):
    out = subprocess.run(
        ["xcrun", "xcresulttool", "get", "test-results", kind, "--path", path],
        capture_output=True, text=True, check=True,
    ).stdout
    return json.loads(out)


def cases(node):
    if node.get("nodeType") == "Test Case":
        yield node
    for child in node.get("children", []):
        yield from cases(child)


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    markdown = "--markdown" in sys.argv
    if not args:
        print("usage: xcresult_summary.py <bundle.xcresult> [--markdown]", file=sys.stderr)
        return 0
    path = args[0]
    if not os.path.exists(path):
        print(f"No result bundle at {path}: xcodebuild stopped before writing one.")
        return 0
    try:
        summary = xcresult("summary", path)
        tests = xcresult("tests", path)
    except (subprocess.CalledProcessError, json.JSONDecodeError) as error:
        print(f"Couldn't read {path}: {error}")
        return 0

    minutes = (summary.get("finishTime", 0) - summary.get("startTime", 0)) / 60
    totals = (f"{summary.get('result', '?')}: {summary.get('passedTests', 0)} passed, "
              f"{summary.get('failedTests', 0)} failed, {summary.get('skippedTests', 0)} skipped "
              f"in {minutes:.0f} min")
    notable = [c for n in tests.get("testNodes", []) for c in cases(n) if c.get("result") in ("Failed", "Skipped")]

    if markdown:
        print(f"### {summary.get('title', 'Tests')}\n\n{totals}\n")
        for case in notable:
            print(f"- **{case.get('result')}** `{case.get('nodeIdentifier')}` ({case.get('duration', '?')})")
            for message in case.get("children", []):
                print(f"  - {message.get('name', '').splitlines()[0] if message.get('name') else ''}")
        print()
    else:
        print(totals)
        for case in notable:
            print(f"{case.get('result').upper()}: {case.get('nodeIdentifier')} ({case.get('duration', '?')})")
            for message in case.get("children", []):
                print(f"    {message.get('name', '')}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
