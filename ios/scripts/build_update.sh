#!/bin/zsh
# Builds what Zereth updates itself with on the iPhone (ios/update-rs) into ios/deps/libzereth_update.dylib; the app
# target's "Embed the updater" puts it in Frameworks, and ZerethUpdate.swift opens it when an update is asked for.
set -e
IOS="$(cd "$(dirname "$0")/.." && pwd)"
cd "$IOS/update-rs"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
export CARGO_TARGET_DIR="$IOS/build/update-rs"
export RUSTFLAGS="-C link-arg=-Wl,-install_name,@rpath/libzereth_update.dylib"
cargo build --release --locked --lib --target aarch64-apple-ios
mkdir -p "$IOS/deps"
cp -f "$CARGO_TARGET_DIR/aarch64-apple-ios/release/libzereth_update.dylib" "$IOS/deps/"
ls -l "$IOS/deps/libzereth_update.dylib"
