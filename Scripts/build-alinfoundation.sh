#!/bin/bash
# Build the scratch AlinFoundation module against CLT only.
#
# Pearcleaner depends on AlinFoundation via SPM inside the Xcode project,
# which cannot be resolved without Xcode. For CLT-only workflows the module
# is checked out into the scratch dir and built here once; the typecheck
# script consumes the resulting .build/debug artifacts. The vendored macro
# plugins are required: CLT's compiler cannot expand @State/@Observable
# macros without them.
set -euo pipefail

SCRATCH="${PEAR_SCRATCH:-$HOME/.jcode/scratch/pearcleaner-git-cleanup}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"

if [ ! -d "$SCRATCH/AlinFoundation" ]; then
    git clone --depth 1 https://github.com/alienator88/AlinFoundation "$SCRATCH/AlinFoundation"
fi

cd "$SCRATCH/AlinFoundation"
DEVELOPER_DIR=/Library/Developer/CommandLineTools swift build \
    -Xswiftc -plugin-path -Xswiftc "$REPO/Vendor/SwiftMacroPlugins"

echo "module at: $SCRATCH/AlinFoundation/.build/debug"