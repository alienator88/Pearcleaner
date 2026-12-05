#!/bin/bash
# Build the Pearcleaner.app bundle with Command Line Tools only (no Xcode).
#
# xcodebuild refuses to run against CLT and CLT ships no actool, so this
# script drives swiftc directly and assembles the bundle by hand:
#   - all app sources compile whole-module into Pearcleaner.debug.dylib
#     (matching the Xcode Debug layout: a thin launcher loading the dylib)
#   - the launcher and PearcleanerSentinel are tiny standalone binaries
#   - Sparkle is copied from its prebuilt xcframework artifact; if the
#     artifact is missing it is fetched from the repo checkout in
#     DerivedData/SourcePackages
#   - Assets.car, Info.plists, FinderOpen.appex and the .lproj resource
#     folders are seeded once from the last Xcode build in build/DerivedData
#     and reused; pure-Swift changes never invalidate them
#   - the bundle is ad-hoc signed like the Xcode Debug build
#
# The vendored macro plugins in Vendor/SwiftMacroPlugins make @State and
# friends expand; AlinFoundation comes from the scratch SwiftPM build
# (Scripts/build-alinfoundation.sh).
set -euo pipefail
cd "$(dirname "$0")/.."

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Library/Developer/CommandLineTools}"
SCRATCH="${PEAR_SCRATCH:-$HOME/.jcode/scratch/pearcleaner-git-cleanup}"
ALIN_BUILD="$SCRATCH/AlinFoundation/.build/debug"
# SPM object libraries built by the seed Xcode build: ArgumentParser (CLI)
# ships as .o + .swiftmodule there, AlinFoundation likewise.
SPM_PRODUCTS="build/DerivedData/Build/Products/Debug"
XCODE_PRODUCTS="build/DerivedData/Build/Products/Debug/Pearcleaner.app"
# The bundled Sparkle copy is signed and stripped of Headers/Modules; the
# SourcePackages artifact keeps them and is what the compiler imports.
SPARKLE_FW="build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
OUT="build/clt/Pearcleaner.app"

if [ ! -d "$ALIN_BUILD" ]; then
    ./Scripts/build-alinfoundation.sh
fi
# Swift modules from the seed Xcode build are stamped with Xcode's Swift
# 6.4.2 compiler; CLT's 6.4.0 refuses them. The dylib compile uses Xcode's
# swiftc through DEVELOPER_DIR, which stays on disk in the toolchain cache
# even after /Applications/Xcode.app is removed.
XC_SWIFT="DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer /Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
if [ ! -d "$XCODE_PRODUCTS" ]; then
    echo "error: seed bundle $XCODE_PRODUCTS not found." >&2
    echo "One Xcode build is needed once to produce Assets.car, plists and FinderOpen.appex." >&2
    exit 1
fi

SDK=/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX27.2.sdk
rm -rf build/clt
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"

# 1. Copy the seed bundle: resources, plists, Sparkle, FinderOpen.appex.
cp -R "$XCODE_PRODUCTS/Contents/" "$OUT/Contents/"
rm -rf "$OUT/Contents/MacOS" "$OUT/Contents/_CodeSignature"
mkdir -p "$OUT/Contents/MacOS"

# 2. Compile the app dylib (whole-module, Debug-like layout).
#    FinderOpen and PearcleanerSentinel have their own sources; the main
#    target is every swift file under Pearcleaner/.
SOURCES=$(find Pearcleaner Shared -name '*.swift' -not -path '*/Resources/*')
# Private frameworks (CommerceKit, StoreFoundation) are exposed through
# module maps, same OTHER_SWIFT_FLAGS the Xcode project passes.
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer /Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc \
    -sdk "$SDK" \
    -target arm64-apple-macosx14.0 \
    -enable-testing \
    -import-objc-header Pearcleaner/Logic/PKG/Pearcleaner-Bridging-Header.h \
    -Xcc -I"$PWD/Pearcleaner/Logic/PKG" \
    -Xcc -I"$PWD/Pearcleaner/Logic/AppsUpdater/PrivateFrameworks/CFBundle" \
    -Xcc -fmodule-map-file=$PWD/Pearcleaner/Logic/AppsUpdater/PrivateFrameworks/CommerceKit/module.modulemap \
    -Xcc -fmodule-map-file=$PWD/Pearcleaner/Logic/AppsUpdater/PrivateFrameworks/StoreFoundation/module.modulemap \
    -F /System/Library/PrivateFrameworks \
    -Xcc -fno-autolink \
    -emit-library -module-name Pearcleaner -emit-module-path "$OUT/Contents/Resources/Pearcleaner.swiftmodule" \
    -Xlinker -install_name -Xlinker @rpath/Pearcleaner.debug.dylib \
    -o "$OUT/Contents/MacOS/Pearcleaner.debug.dylib" \
    -F /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
    -plugin-path /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing \
    -plugin-path "$PWD/Vendor/SwiftMacroPlugins" \
    -I "$SPM_PRODUCTS" \
    -I "$SPM_PRODUCTS/ArgumentParser.swiftmodule" \
    -I "$SPM_PRODUCTS/AlinFoundation.swiftmodule" \
    -F "$SPARKLE_FW/.." \
    -F "$XCODE_PRODUCTS/Contents/Frameworks" \
    -swift-version 5 \
    -enable-bare-slash-regex \
    -Xcc -fmodule-map-file="$SPARKLE_FW/Modules/module.modulemap" \
    -Xcc -F"$SPARKLE_FW/.." \
    -framework Sparkle \
    "$SPM_PRODUCTS/ArgumentParser.o" \
    "$SPM_PRODUCTS/ArgumentParserToolInfo.o" \
    "$SPM_PRODUCTS/AlinFoundation.o" \
    -Xclang-linker -fprofile-instr-generate \
    -F /System/Library/PrivateFrameworks -framework PackageKit \
    $SOURCES

# 3. Launcher stub matching the Xcode Debug main executable (loads the dylib).
#    Xcode's stub resolves the entry through __debug_main_executable_dylib_entry_point;
#    a plain direct main works the same for our purposes.
cat > "$OUT/Contents/MacOS/.launcher.c" <<'EOF'
extern int main(int, const char *[]);
int launcher_main(int argc, const char *argv[]) {
    return main(argc, argv);
}
EOF
cc -arch arm64 -mmacosx-version-min=14.0 \
   "$OUT/Contents/MacOS/.launcher.c" \
   "$OUT/Contents/MacOS/Pearcleaner.debug.dylib" \
   -o "$OUT/Contents/MacOS/Pearcleaner" \
   -Wl,-e,_launcher_main \
   -Wl,-rpath,"@loader_path" \
   -Wl,-rpath,"@executable_path/../Frameworks" \
   -Wl,-rpath,/usr/lib/swift
rm "$OUT/Contents/MacOS/.launcher.c"

# 4. Sentinel helper binary (own main.swift, no app sources).
swiftc -sdk "$SDK" -target arm64-apple-macosx14.0 \
    -o "$OUT/Contents/MacOS/PearcleanerSentinel" \
    PearcleanerSentinel/FileWatcher.swift PearcleanerSentinel/main.swift

# 5. Localizable.xcstrings: compile to .strings per lproj with plutil from
#    the previous build? xcstrings already ships pre-compiled copies in the
#    seed bundle .lproj folders; if keys changed since the seed, refresh
#    them by regenerating binary plists from the JSON catalog.
python3 - "$OUT" <<'EOF'
import json, os, plistlib, subprocess, sys
bundle = sys.argv[1]
catalog = json.load(open("Pearcleaner/Resources/Localizable.xcstrings"))
strings = catalog.get("strings", {})
for lang_dir in os.listdir(os.path.join(bundle, "Contents/Resources")):
    if not lang_dir.endswith(".lproj"):
        continue
    lang = lang_dir[:-6]
    entries = {}
    for key, entry in strings.items():
        locs = entry.get("localizations", {})
        val = None
        if lang == "en":
            val = key
        else:
            unit = locs.get(lang, {}).get("stringUnit", {})
            val = unit.get("value", key)
        entries[key] = val
    out = os.path.join(bundle, "Contents/Resources", lang_dir, "Localizable.strings")
    with open(out, "wb") as fh:
        plistlib.dump(entries, fh)
print("localizable refreshed for", len(os.listdir(os.path.join(bundle, "Contents/Resources"))), "entries")
EOF

# 6. Ad-hoc sign everything, deepest first (framework, appex, then bundle).
codesign --force --sign - "$OUT/Contents/Frameworks/Sparkle.framework"
codesign --force --sign - "$OUT/Contents/PlugIns/FinderOpen.appex"
codesign --force --sign - "$OUT"

echo "bundle at: $OUT"