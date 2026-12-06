#!/bin/bash
# Typecheck the Git cleanup feature without opening Xcode.
#
# Works with only Command Line Tools installed (no Xcode): the compiler
# needs the libSwiftUIMacros plugin for @State/@Binding and friends, which
# CLT does not ship. The dylibs in Vendor/SwiftMacroPlugins are copied
# from a full Xcode install (Platforms/MacOSX.platform/Developer/usr/lib/
# swift/host/plugins) so this repo is self-contained. The Testing plugin
# path makes the Swift Testing macros resolve, and AlinFoundation is
# built locally with SwiftPM. DEVELOPER_DIR is pinned to CLT so the SDK
# matches the one the scratch AlinFoundation module was built with; a
# full Xcode install changes the default SDK otherwise.
set -euo pipefail
cd "$(dirname "$0")/.."

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Library/Developer/CommandLineTools}"
ALIN_BUILD="${ALIN_BUILD:-$HOME/.jcode/scratch/pearcleaner-git-cleanup/AlinFoundation/.build/debug}"

swiftc -typecheck \
  -sdk "$(xcrun --show-sdk-path)" \
  -F /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -plugin-path /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing \
  -plugin-path "$PWD/Vendor/SwiftMacroPlugins" \
  -I "$ALIN_BUILD" \
  Pearcleaner/Logic/GitCleanup/*.swift \
  Pearcleaner/Logic/SortDirection.swift \
  Pearcleaner/Style/SortDirectionToggle.swift \
  Pearcleaner/Views/GitCleanupView/*.swift \
  Pearcleaner/Style/Theme.swift \
  Pearcleaner/Style/PearGroupBox.swift \
  Pearcleaner/Style/ControlGroupChrome.swift \
  Pearcleaner/Style/CircularProgressView.swift \
  Pearcleaner/Logic/Utilities.swift \
  Pearcleaner/Views/Components/StandardSheetView.swift