#!/bin/sh
# Compiles the code that only exists on an iPhone (UIKit, PushKit, CallKit, WidgetKit), in Swift 5 and in Swift 6, on any Mac:
# the command line tools are enough, with no simulator. It goes by Mac Catalyst, which has all of them but ActivityKit, so the
# code of the live activities is left out. The builds with Xcode in CONTRIBUTING.md are the ones that count.
set -eu
cd "$(dirname "$0")/.."
sdk=$(xcrun --sdk macosx --show-sdk-path)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/tests"
cp -R Sources "$work/Sources"
cp Tests/PushrouteTests/ReadmeSnippets.swift "$work/tests/"
find "$work" -name '*.swift' -exec sed -i '' 's/canImport(ActivityKit)/canImport(ActivityKit) \&\& !targetEnvironment(macCatalyst)/' {} +
for version in 5 6; do
  compile() {
    swiftc -sdk "$sdk" -target "$(uname -m)-apple-ios15.0-macabi" -Fsystem "$sdk/System/iOSSupport/System/Library/Frameworks" \
      -swift-version "$version" -parse-as-library -suppress-warnings -I "$work/$version" "$@"
  }
  mkdir "$work/$version"
  for module in Pushroute PushrouteCalls; do
    compile -emit-module -module-name "$module" -emit-module-path "$work/$version/$module.swiftmodule" "$work/Sources/$module"/*.swift
  done
  compile -typecheck -module-name Snippets "$work/tests/ReadmeSnippets.swift"
  echo "Swift $version: compiles"
done
