#!/bin/bash
# Run the Git cleanup service tests under the SPM coverage harness.
#
# Works with only Command Line Tools installed (no Xcode): Swift Testing
# ships in CLT, XCTest does not. The two extra flag pairs point the
# compiler at CLT's Testing.framework and the libTestingMacros plugin
# directory, which SPM only discovers automatically for packages created
# with newer tools versions. --build-system native because SwiftBuild
# (the default) cannot resolve the Testing framework paths here.
set -euo pipefail
cd "$(dirname "$0")/.."
./Scripts/copy-gitcleanup-tests.sh
exec swift test --filter GitCleanupServiceTests --build-system native \
  -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing