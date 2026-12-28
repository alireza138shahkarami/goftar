#!/bin/bash
# Run once on the Mac. Needs Xcode and Homebrew.
set -e
cd "$(dirname "$0")"
brew install rustup xcodegen
export PATH="$(brew --prefix rustup)/bin:$PATH"
rustup toolchain install stable --profile minimal
rustup target add --toolchain stable aarch64-apple-ios
[ -d vendor/tinyasr ] || git clone https://github.com/dkaraush/tinyasr.git vendor/tinyasr
git -C vendor/tinyasr checkout --detach 5ee3fa3c24119d34ef9789da3b27111e1c1d40c8
export RUSTC="$(rustup which --toolchain stable rustc)"
(cd vendor/tinyasr && "$(rustup which --toolchain stable cargo)" build --release --features c-api --target aarch64-apple-ios)
mkdir -p vendor/headers Models/TinyASR
cp vendor/tinyasr/include/tinyasr.h vendor/headers/
printf 'module TinyASR {\n  header "tinyasr.h"\n  link "tinyasr"\n  export *\n}\n' > vendor/headers/module.modulemap
rm -rf vendor/TinyASR.xcframework
xcodebuild -create-xcframework -library vendor/tinyasr/target/aarch64-apple-ios/release/libtinyasr.a -headers vendor/headers -output vendor/TinyASR.xcframework
for f in en-fa.tzf silero_vad.onnx; do gunzip -c vendor/tinyasr/models/$f.gz > Models/TinyASR/$f; done
xcodegen
[ -n "$CI" ] || open Goftar.xcodeproj
