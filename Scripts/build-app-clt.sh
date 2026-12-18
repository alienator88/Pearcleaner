#!/bin/bash
# Build the Pearcleaner.app bundle with Command Line Tools only (no Xcode).
#
# CLT ships no actool and xcodebuild refuses to run against it, so this
# script drives swiftc directly and assembles the bundle by hand:
#   - ArgumentParser, AlinFoundation and Sparkle are built under CLT by a
#     scratch SwiftPM package (their .o files are linked into the app dylib
#     and their swiftmodules are imported; CLT swiftc accepts only modules
#     it stamped itself, so the seed Xcode products are not usable here)
#   - Sparkle ships as a binary xcframework artifact; the copy SwiftPM
#     extracts into .build/debug keeps Headers + Modules and also becomes
#     the framework embedded in Contents/Frameworks
#   - Glass.icns comes from iconutil over the Pear Resources/Icons pngs
#     (the .icon folder next to them is Xcode's modern icon format,
#     which iconutil cannot read)
#   - Assets.car is skipped: Pearcleaner/Resources/Assets.xcassets holds
#     only AccentColor.colorset and no source reads named assets from the
#     catalog at runtime, so no actool output is needed
#   - all app sources compile whole-module into Pearcleaner.debug.dylib
#     (matching the Xcode Debug layout: a thin launcher loading the dylib)
#   - the launcher, FinderOpen.appex and PearcleanerSentinel are tiny
#     standalone binaries
#   - the bundle is ad-hoc signed like the Xcode Debug build
#
# The vendored macro plugins in Vendor/SwiftMacroPlugins are required for
# the AlinFoundation build and the app compile: CLT's compiler cannot
# expand @State/@Observable without them.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO="$PWD"

die() { echo "error: $*" >&2; exit 1; }

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Library/Developer/CommandLineTools}"
SCRATCH="${PEAR_SCRATCH:-$HOME/.jcode/scratch/pearcleaner-git-cleanup}"
DEPS="$SCRATCH/deps"
DEPS_BUILD="$DEPS/.build/debug"
OUT="build/clt/Pearcleaner.app"
APP_VERSION="5.6.0"
APP_BUILD="123"
LANGS="en de es fr id it ja ko pl pt-BR pt-PT ru sk sl tr uk vi zh-HK zh-Hans zh-Hant"
SENTINEL_PLIST="com.alienator88.PearcleanerSentinel.plist"

SDK="$(xcrun --show-sdk-path)"
[ -d "$SDK" ] || die "no macOS SDK under CLT; is xcode-select pointing at /Library/Developer/CommandLineTools?"
[ -d "Vendor/SwiftMacroPlugins" ] || die "Vendor/SwiftMacroPlugins missing"
[ -d "Pear Resources/Icons" ] || die "'Pear Resources/Icons' missing (source pngs for Glass.icns)"

# --- 1. scratch SwiftPM build of the three SPM dependencies -------------
# The deps package clones the repos once and always builds them with CLT
# swiftc, so the .o files and swiftmodules are accepted by the compile
# below. AlinFoundation's @State macros need the vendored plugin path.
# The clones live next to the package as path deps because SwiftPM's
# own clone (libgit2) fails on some networks where plain git works.
if [ ! -f "$DEPS/Package.swift" ]; then
    cat > "$DEPS/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PearDeps",
    platforms: [.macOS(.v14)],
    products: [.library(name: "PearDeps", targets: ["PearDeps"])],
    dependencies: [
        .package(name: "ArgumentParser", path: "ArgumentParser"),
        .package(name: "AlinFoundation", path: "AlinFoundation"),
        .package(name: "Sparkle", path: "Sparkle"),
    ],
    targets: [
        .target(name: "PearDeps", dependencies: [
            .product(name: "ArgumentParser", package: "ArgumentParser"),
            .product(name: "AlinFoundation", package: "AlinFoundation"),
            .product(name: "Sparkle", package: "Sparkle"),
        ])
    ]
)
EOF
fi
for dep in AlinFoundation Sparkle ArgumentParser; do
    if [ ! -f "$DEPS/$dep/Package.swift" ]; then
        case "$dep" in
            AlinFoundation) url=https://github.com/alienator88/AlinFoundation; ref=main ;;
            Sparkle) url=https://github.com/sparkle-project/Sparkle; ref=2.8.0 ;;
            ArgumentParser) url=https://github.com/apple/swift-argument-parser; ref=1.5.1 ;;
        esac
        git clone --depth 1 -b "$ref" "$url" "$DEPS/$dep" \
            || git -c http.proxy=socks5h://127.0.0.1:1080 clone --depth 1 -b "$ref" "$url" "$DEPS/$dep" \
            || die "cannot clone $url (direct and socks5h://127.0.0.1:1080 both failed)"
    fi
done
mkdir -p "$DEPS/Sources/Deps"
if [ ! -f "$DEPS/Sources/Deps/lib.swift" ]; then
    printf 'import ArgumentParser\nimport AlinFoundation\nimport Sparkle\n' > "$DEPS/Sources/Deps/lib.swift"
fi
( cd "$DEPS" && swift build \
    -Xswiftc -plugin-path -Xswiftc "$REPO/Vendor/SwiftMacroPlugins" ) \
    || die "swift build of deps failed in $DEPS"
for f in ArgumentParser.o ArgumentParserToolInfo.o AlinFoundation.o \
         ArgumentParser.swiftmodule ArgumentParserToolInfo.swiftmodule AlinFoundation.swiftmodule; do
    [ -e "$DEPS_BUILD/$f" ] || die "$DEPS_BUILD/$f missing after swift build"
done
[ -d "$DEPS_BUILD/Sparkle.framework/Headers" ] || die "Sparkle.framework (Headers) missing after swift build"

rm -rf build/clt
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources" "$OUT/Contents/Frameworks" \
         "$OUT/Contents/PlugIns/FinderOpen.appex/Contents/MacOS" \
         "$OUT/Contents/PlugIns/FinderOpen.appex/Contents/Resources" \
         "$OUT/Contents/Library/LaunchAgents"

# --- 2. Glass.icns via iconutil from the repo pngs ----------------------
ICONSET="$SCRATCH/Glass.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for png in "Pear Resources/Icons"/icon_*.png; do
    [ -f "$png" ] || die "no icon_*.png in Pear Resources/Icons"
    cp "$png" "$ICONSET/$(basename "$png" .png).png"
done
iconutil -c icns "$ICONSET" -o "$OUT/Contents/Resources/Glass.icns" \
    || die "iconutil failed to build Glass.icns"

# --- 3. app Info.plist: repo plist + the keys Xcode generated ------------
cp Pearcleaner/Resources/Info.plist "$OUT/Contents/Info.plist"
plutil -insert CFBundleExecutable -string "Pearcleaner" "$OUT/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string "com.alienator88.Pearcleaner" "$OUT/Contents/Info.plist"
plutil -insert CFBundleName -string "Pearcleaner" "$OUT/Contents/Info.plist"
plutil -insert CFBundleDisplayName -string "Pearcleaner" "$OUT/Contents/Info.plist"
plutil -insert CFBundlePackageType -string "APPL" "$OUT/Contents/Info.plist"
plutil -insert CFBundleShortVersionString -string "$APP_VERSION" "$OUT/Contents/Info.plist"
plutil -insert CFBundleVersion -string "$APP_BUILD" "$OUT/Contents/Info.plist"
plutil -insert CFBundleInfoDictionaryVersion -string "6.0" "$OUT/Contents/Info.plist"
plutil -insert CFBundleDevelopmentRegion -string "en" "$OUT/Contents/Info.plist"
plutil -insert LSMinimumSystemVersion -string "14.0" "$OUT/Contents/Info.plist"
plutil -insert CFBundleIconFile -string "Glass" "$OUT/Contents/Info.plist"
plutil -insert CFBundleIconName -string "Glass" "$OUT/Contents/Info.plist"
plutil -insert CFBundleSupportedPlatforms -json '["MacOSX"]' "$OUT/Contents/Info.plist"
plutil -insert NSPrincipalClass -string "NSApplication" "$OUT/Contents/Info.plist"
plutil -insert NSAccentColorName -string "AccentColor" "$OUT/Contents/Info.plist"
plutil -insert LSApplicationCategoryType -string "public.app-category.utilities" "$OUT/Contents/Info.plist"
plutil -insert NSSystemAdministrationUsageDescription -string \
    "Pearcleaner requires full disk access to be able to delete files in locations with no permission" \
    "$OUT/Contents/Info.plist"
plutil -insert NSSystemExtensionUsageDescription -string \
    "Pearcleaner requires this permission for the Finder Extension" \
    "$OUT/Contents/Info.plist"
printf 'APPL????' > "$OUT/Contents/PkgInfo"
# The repo plist carries CFBundleGetInfoString ""; Xcode's generated output
# drops it, so remove it to match the seed bundle.
plutil -remove CFBundleGetInfoString "$OUT/Contents/Info.plist"

# --- 4. app dylib (whole-module, Debug-like layout) -----------------------
# FinderOpen and PearcleanerSentinel have their own sources; the main
# target is every swift file under Pearcleaner/ and Shared/.
SOURCES=$(find Pearcleaner Shared -name '*.swift' -not -path '*/Resources/*')
# Private frameworks (CommerceKit, StoreFoundation) are exposed through
# module maps, same OTHER_SWIFT_FLAGS the Xcode project passes.
swiftc \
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
    -I "$DEPS_BUILD" \
    -I "$DEPS_BUILD/ArgumentParser.swiftmodule" \
    -I "$DEPS_BUILD/AlinFoundation.swiftmodule" \
    -F "$DEPS_BUILD" \
    -swift-version 5 \
    -enable-bare-slash-regex \
    -Xcc -fmodule-map-file="$DEPS_BUILD/Sparkle.framework/Modules/module.modulemap" \
    -Xcc -F"$DEPS_BUILD" \
    -framework Sparkle \
    "$DEPS_BUILD/ArgumentParser.o" \
    "$DEPS_BUILD/ArgumentParserToolInfo.o" \
    "$DEPS_BUILD/AlinFoundation.o" \
    -Xclang-linker -fprofile-instr-generate \
    -F /System/Library/PrivateFrameworks -framework PackageKit \
    $SOURCES

# --- 5. launcher stub (loads the dylib, Xcode Debug main executable) ----
# Xcode's stub resolves the entry through __debug_main_executable_dylib_entry_point;
# a plain direct main works the same for our purposes.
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

# --- 6. FinderOpen.appex from source -------------------------------------
APPEX="$OUT/Contents/PlugIns/FinderOpen.appex"
# FinderOpen.swift reads UserDefaults.showAppIconInMenu, defined in Shared.
# A FinderSync extension has no main(): Xcode links with NSExtensionMain as
# the entry point, so the symbol is set explicitly on the linker line.
swiftc -sdk "$SDK" -target arm64-apple-macosx14.0 -swift-version 5 \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -o "$APPEX/Contents/MacOS/FinderOpen" \
    FinderOpen/FinderOpen.swift Shared/AppGroupDefaults.swift
# Info.plist: repo template + the keys Xcode generated for the appex target.
cp FinderOpen/Info.plist "$APPEX/Contents/Info.plist"
plutil -insert CFBundleExecutable -string "FinderOpen" "$APPEX/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string "com.alienator88.Pearcleaner.FinderOpen" "$APPEX/Contents/Info.plist"
plutil -insert CFBundleName -string "FinderOpen" "$APPEX/Contents/Info.plist"
plutil -insert CFBundleDisplayName -string "FinderOpen" "$APPEX/Contents/Info.plist"
plutil -insert CFBundlePackageType -string "XPC!" "$APPEX/Contents/Info.plist"
plutil -insert CFBundleShortVersionString -string "$APP_VERSION" "$APPEX/Contents/Info.plist"
plutil -insert CFBundleVersion -string "$APP_BUILD" "$APPEX/Contents/Info.plist"
plutil -insert CFBundleInfoDictionaryVersion -string "6.0" "$APPEX/Contents/Info.plist"
plutil -insert CFBundleDevelopmentRegion -string "en" "$APPEX/Contents/Info.plist"
plutil -insert LSMinimumSystemVersion -string "14.0" "$APPEX/Contents/Info.plist"
plutil -insert CFBundleSupportedPlatforms -json '["MacOSX"]' "$APPEX/Contents/Info.plist"
plutil -insert LSApplicationCategoryType -string "" "$APPEX/Contents/Info.plist"
plutil -insert LSUIElement -bool true "$APPEX/Contents/Info.plist"
# Xcode expands this build-setting placeholder at plist generation time.
plutil -replace NSExtension.NSExtensionPrincipalClass -string "FinderOpen.FinderOpen" "$APPEX/Contents/Info.plist"
# App icon falls back to NSImage(named: "Glass"), which finds Glass.icns in
# the app bundle when the appex carries none; skip the imageset .car.

# --- 7. lproj Localizable.strings from the xcstrings catalogs ------------
# xcstrings is JSON; compile per-language .strings (binary plist) so
# Bundle.localizedString works without Xcode's stringsdict tooling.
LANG_LIST="$LANGS" python3 - "$OUT" "$APPEX" <<'EOF'
import json, os, plistlib, sys

app_bundle, appex_bundle = sys.argv[1], sys.argv[2]
langs = os.environ["LANG_LIST"].split()

def emit(catalog_path, res_dir):
    catalog = json.load(open(catalog_path))
    strings = catalog.get("strings", {})
    for lang in langs:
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
        out_dir = os.path.join(res_dir, lang + ".lproj")
        os.makedirs(out_dir, exist_ok=True)
        out = os.path.join(out_dir, "Localizable.strings")
        with open(out, "wb") as fh:
            plistlib.dump(entries, fh)

emit("Pearcleaner/Resources/Localizable.xcstrings",
     os.path.join(app_bundle, "Contents", "Resources"))
emit("FinderOpen/Localizable.xcstrings",
     os.path.join(appex_bundle, "Contents", "Resources"))
print("localizable refreshed for", len(langs), "languages")
EOF

# --- 8. Sparkle framework, resources, sentinel agent -----------------------
# Copy the SwiftPM-extracted framework; it is the only copy that keeps
# Headers + Modules (importable) and its layout matches the Xcode-embedded
# one: Versions/B with Autoupdate, XPCServices, Updater.app.
rm -rf "$OUT/Contents/Frameworks/Sparkle.framework"
cp -R "$DEPS_BUILD/Sparkle.framework" "$OUT/Contents/Frameworks/Sparkle.framework"
chmod -R u+w "$OUT/Contents/Frameworks/Sparkle.framework"
rm -rf "$OUT/Contents/Frameworks/Sparkle.framework/Versions/B/_CodeSignature"

cp Pearcleaner/Resources/askpass.sh "$OUT/Contents/Resources/askpass.sh"
chmod +x "$OUT/Contents/Resources/askpass.sh"

# The app registers this agent with SMAppService.agent(plistName:) and the
# file must live in the bundle's Contents/Library/LaunchAgents.
[ -f "PearcleanerSentinel/$SENTINEL_PLIST" ] || die "PearcleanerSentinel/$SENTINEL_PLIST missing"
cp "PearcleanerSentinel/$SENTINEL_PLIST" "$OUT/Contents/Library/LaunchAgents/$SENTINEL_PLIST"

# --- 9. Sentinel helper binary (own main.swift, no app sources) ----------
swiftc -sdk "$SDK" -target arm64-apple-macosx14.0 \
    -o "$OUT/Contents/MacOS/PearcleanerSentinel" \
    PearcleanerSentinel/FileWatcher.swift PearcleanerSentinel/main.swift

# --- 10. Ad-hoc sign everything, deepest first ---------------------------
codesign --force --sign - "$OUT/Contents/Frameworks/Sparkle.framework"
codesign --force --sign - "$OUT/Contents/PlugIns/FinderOpen.appex"
codesign --force --sign - "$OUT"

echo "bundle at: $OUT"
echo "vendored from scratch (CLT only): ArgumentParser + AlinFoundation + Sparkle (.o + swiftmodules in $DEPS_BUILD)"
echo "built: app dylib, launcher, FinderOpen.appex, PearcleanerSentinel, Glass.icns (iconutil), Info.plists (plutil), Localizable.strings x${LANGS%% *}langs"