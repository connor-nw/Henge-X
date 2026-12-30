#!/bin/zsh
# Optional APIs newer than some SDKs: compiled in only when this SDK has them. Decided by type-checking a one-line probe
# against the SDK (not by searching headers), as WindowsiOS X does for UIHingeInteraction. Prints the Swift conditions
# to build Zereth with, on one line; what each means goes to stderr.
set -e
SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
CONDITIONS=()
has() { printf "$1" > "$WORK/probe.swift"; xcrun --sdk iphoneos swiftc -typecheck -sdk "$SDK_PATH" -target arm64-apple-ios17.0 "$WORK/probe.swift" >/dev/null 2>&1; }
if has 'import SwiftUI\n@available(iOS 27.0, *) func probe(_ v: some View) -> some View { v.sceneAccessory { ExternalNonInteractiveAccessory { Color.black } } }\n'; then
    CONDITIONS+=HENGE_SCENE_ACCESSORY
    echo "iOS SDK $(xcrun --sdk iphoneos --show-sdk-version): external display scene accessory (iOS 27) compiled in" >&2
else
    echo "iOS SDK $(xcrun --sdk iphoneos --show-sdk-version): no scene accessory API; external displays use the scene delegate on every iOS" >&2
fi
# The iPhone Duo's hinge sensor (UIHingeInteraction, iOS 27.1 SDK), as WindowsiOS X probes it.
if has 'import UIKit\n@available(iOS 27.1, *) func probe(_ v: UIView) { v.addInteraction(UIHingeInteraction { _, u in if let h = u.hinge { _ = (h.status.rawValue, Double(h.angle)) } }) }\n'; then
    CONDITIONS+=HENGEX_HINGE
    echo "UIHingeInteraction: yes (iPhone Duo hinge sensor compiled in)" >&2
else
    echo "UIHingeInteraction: not in this SDK, building without the hinge sensor" >&2
fi
echo "$CONDITIONS"
