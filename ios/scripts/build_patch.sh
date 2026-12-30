#!/bin/zsh
# Builds a patch of Zereth, a change it takes while it runs (ZerethPatch): build_patch.sh OUT FILE.swift...
# The sources here must be those of the Zereth it is for. Its files replace functions of the app with
# @_dynamicReplacement(for:), the private ones too, seen with
#   @_private(sourceFile: "Bureau.swift") import Henge
# They can add functions and types, not stored properties to the app's own. Only the app's Swift interface is made for
# it, nothing else of Zereth: about a minute.
set -e
IOS="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$1"; shift
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
MODULE="$IOS/build/patch-module"
SOURCES=("$IOS"/Henge/**/*.swift(N) "$IOS/HengeJITHelper/HengeJITMessages.swift")
COMMON=(-swift-version 5 -sdk "$SDK" -target arm64-apple-ios17.0
    -Xcc "-I$IOS/../core" -Xcc "-I$IOS/../host" -Xcc "-I$IOS/../devices" -Xcc "-I$IOS/Henge" -Xcc "-I$IOS/Henge/Native")
# As package_ipa.sh decides them.
CONDITIONS=($("$IOS/scripts/conditions.sh"))
STAMP="$(cat "$SOURCES[@]" "$IOS"/Henge/*.h "$IOS"/Henge/Native/*.h(N) | shasum -a 256 | cut -c1-40) $SDK $CONDITIONS"
if [ "$(cat "$MODULE/stamp" 2>/dev/null)" != "$STAMP" ]; then
    rm -rf "$MODULE"; mkdir -p "$MODULE"
    xcrun --sdk iphoneos swiftc -emit-module -module-name Henge -O -whole-module-optimization "${COMMON[@]}" \
        "${(@)CONDITIONS/#/-D}" -import-objc-header "$IOS/Henge/HengeBridge.h" \
        -Xfrontend -enable-implicit-dynamic -Xfrontend -enable-private-imports -suppress-warnings \
        -emit-module-path "$MODULE/Henge.swiftmodule" "$SOURCES[@]"
    echo "$STAMP" > "$MODULE/stamp"
fi
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
NAME="ZerethPatch_$(cat "$@" | shasum -a 256 | cut -c1-12)"
# Its debug and file names carry no path of the computer that builds it.
xcrun --sdk iphoneos swiftc -O -whole-module-optimization -parse-as-library -module-name "$NAME" "${COMMON[@]}" \
    -I "$MODULE" -file-prefix-map "$IOS=ios" -emit-object -o "$WORK/patch.o" "$@"
TOOLCHAIN="$(dirname "$(dirname "$(xcrun --find swiftc)")")"
# What it uses of the app is found in the running one.
xcrun --sdk iphoneos clang -target arm64-apple-ios17.0 -isysroot "$SDK" -bundle -undefined dynamic_lookup \
    -L"$TOOLCHAIN/lib/swift/iphoneos" -L"$SDK/usr/lib/swift" -Wl,-rpath,/usr/lib/swift -Wl,-x -o "$WORK/patch" "$WORK/patch.o"
mv -f "$WORK/patch" "$OUT"
echo "==> $OUT ($(du -h "$OUT" | cut -f1 | tr -d ' '))"
