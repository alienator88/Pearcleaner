#!/bin/bash
# Keep TestsPackages/GitCleanupCoverage/Tests/GitCleanupServiceTests.swift in
# sync with PearcleanerTests/GitCleanupServiceTests.swift: SPM test targets
# cannot include files outside their declared path, so the suite runs under
# the coverage harness via this header-swapped copy.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="TestsPackages/GitCleanupCoverage/Tests/GitCleanupServiceTests.swift"
{
    echo '// Wrapper so the PearcleanerTests suite runs under the SPM coverage harness'
    echo '// without Xcode: the production test file is mirrored into the SPM test'
    echo '// target via this copy step because SPM cannot include files outside the'
    echo "// package's declared test path."
    echo '//'
    echo '// The production suite lives at PearcleanerTests/GitCleanupServiceTests.swift;'
    echo '// edit it there, this script re-syncs the copy before every test run.'
    echo
    echo 'import Testing'
    echo 'import Foundation'
    echo '@testable import GitCleanupCoverage'
    echo
    sed -n '14,$'p PearcleanerTests/GitCleanupServiceTests.swift
} > "$OUT"

OUT="TestsPackages/GitCleanupCoverage/Tests/GitCleanupEngineTests.swift"
{
    echo '// Wrapper so the PearcleanerTests suite runs under the SPM coverage harness'
    echo '// without Xcode: the production test file is mirrored into the SPM test'
    echo '// target via this copy step because SPM cannot include files outside the'
    echo "// package's declared test path."
    echo '//'
    echo '// The production suite lives at PearcleanerTests/GitCleanupEngineTests.swift;'
    echo '// edit it there, this script re-syncs the copy before every test run.'
    echo
    echo 'import Testing'
    echo 'import Foundation'
    echo '@testable import GitCleanupCoverage'
    echo
    sed -n '14,$'p PearcleanerTests/GitCleanupEngineTests.swift
} > "$OUT"
