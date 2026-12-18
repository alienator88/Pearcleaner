#!/usr/bin/env python3
"""Coverage gate for the brew leaves/graph feature.

Compares added lines of the feature commits against xccov line hits.
Exit 0 only when every added executable line is covered.

Usage: python3 scripts/coverage_gate.py [base_commit]

base_commit defaults to the parent of the feature commit; the working tree
(including uncommitted seams and new engine files) is the comparison head.
"""

import glob
import json
import os
import re
import shutil
import subprocess
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

BASE = sys.argv[1] if len(sys.argv) > 1 else "dce9c1d^"
DERIVED = os.path.join(REPO, "build", "CoverageDerivedData")


def run(cmd, cwd=REPO, check=True):
    result = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    if check and result.returncode != 0:
        print(f"command failed: {' '.join(cmd)}", file=sys.stderr)
        print(result.stdout[-3000:], file=sys.stderr)
        print(result.stderr[-3000:], file=sys.stderr)
        sys.exit(1)
    return result.stdout


def changed_files():
    """Swift files carrying feature work: base-commit diff vs working tree,
    plus untracked new engine files."""
    out = run(["git", "diff", "--name-only", BASE])
    files = [f for f in out.splitlines() if f.endswith(".swift")]
    # Untracked sources belong to the feature too (engines), all their lines count.
    untracked = run(["git", "ls-files", "--others", "--exclude-standard", "Pearcleaner"])
    files += [f for f in untracked.splitlines() if f.endswith(".swift")]
    # Coverage is only required for the app target sources
    files = [f for f in files if f.startswith("Pearcleaner/") and os.path.exists(os.path.join(REPO, f))]
    return sorted(set(files))


def added_lines(rel_path):
    """Line numbers in the working-tree version of rel_path that the diff added.

    Untracked files count every line as added.
    """
    tracked = run(["git", "ls-files", "--error-unmatch", rel_path], check=False)
    if not tracked.strip():
        with open(os.path.join(REPO, rel_path), encoding="utf-8") as fh:
            return list(range(1, sum(1 for _ in fh) + 1))
    out = run(["git", "diff", "-U0", BASE, "--", rel_path])
    added = []
    new_line = None
    for line in out.splitlines():
        m = re.match(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@", line)
        if m:
            new_line = int(m.group(1))
            continue
        if new_line is None:
            continue
        if line.startswith("+"):
            added.append(new_line)
            new_line += 1
        elif line.startswith("-"):
            pass  # deletions do not advance the new-file counter
        else:
            new_line += 1
    return added


def run_tests_with_coverage():
    shutil.rmtree(DERIVED, ignore_errors=True)
    cmd = [
        "xcodebuild", "test",
        "-project", "Pearcleaner.xcodeproj",
        "-scheme", "Pearcleaner Debug",
        "-destination", "platform=macOS",
        "-only-testing:PearcleanerTests",
        "-derivedDataPath", DERIVED,
        "-enableCodeCoverage", "YES",
        "CODE_SIGNING_ALLOWED=NO", "CODE_SIGN_IDENTITY=-", "CODE_SIGNING_REQUIRED=NO",
    ]
    result = subprocess.run(cmd, cwd=REPO, capture_output=True, text=True)
    if "TEST SUCCEEDED" not in result.stdout:
        print("test run failed:", file=sys.stderr)
        for line in result.stdout.splitlines():
            if "error:" in line or "failed" in line.lower():
                print(line, file=sys.stderr)
        sys.exit(1)
    results = sorted(glob.glob(os.path.join(DERIVED, "Logs", "Test", "*.xcresult")))
    if not results:
        print("no xcresult found", file=sys.stderr)
        sys.exit(1)
    return results[-1]


def line_coverage(xcresult, rel_path):
    """Per-line execution info for rel_path from the xccov archive.

    Returns {line_number: (is_executable, execution_count)}.
    """
    abs_path = os.path.join(REPO, rel_path)
    out = subprocess.run(
        ["xcrun", "xccov", "view", "--archive", "--file", abs_path, "--json", xcresult],
        capture_output=True, text=True
    )
    if out.returncode != 0 or not out.stdout.strip():
        return {}
    data = json.loads(out.stdout)
    entries = data.get(abs_path, [])
    return {
        e["line"]: (e.get("isExecutable", False), e.get("executionCount", 0))
        for e in entries
    }


def main():
    files = changed_files()
    if not files:
        print("no changed Swift files")
        sys.exit(0)

    print("Running tests with coverage...")
    xcresult = run_tests_with_coverage()

    total_changed = 0
    total_covered = 0
    report_lines = []

    for rel in files:
        added = added_lines(rel)
        if not added:
            continue
        info = line_coverage(xcresult, rel)
        if not info:
            report_lines.append(f"MISS {rel}: no coverage data for file")
            total_changed += len(added)
            continue
        missed = []
        for line in added:
            is_exec, count = info.get(line, (False, 0))
            if is_exec and count == 0:
                missed.append(line)
        covered_count = len(added) - len(missed)
        total_changed += len(added)
        total_covered += covered_count
        pct = 100.0 * covered_count / len(added)
        status = "OK  " if not missed else "MISS"
        report_lines.append(f"{status} {rel}: {covered_count}/{len(added)} ({pct:.0f}%)")
        if missed:
            report_lines.append(f"     uncovered executable lines: {missed}")

    for line in report_lines:
        print(line)

    print(f"\nTOTAL: {total_covered}/{total_changed} changed lines covered")
    if total_covered < total_changed:
        print("COVERAGE GATE FAILED")
        sys.exit(1)
    print("COVERAGE GATE PASSED")


if __name__ == "__main__":
    main()