#!/bin/sh
# What the SDK adds to an app: its code and data, built for iPhones in Release, against a limit in bytes. A change that goes
# over says so in its pull request and moves the limit, with the guide's "What the SDK adds to an app".
set -eu
cd "$(dirname "$0")/.."
LIMIT=1638400
products=$(mktemp -d)
trap 'rm -rf "$products"' EXIT
# The scheme has the tests too, and with them the counters of the coverage, which no app gets.
xcodebuild -scheme Pushroute -configuration Release -destination 'generic/platform=iOS' -derivedDataPath "$products" CLANG_COVERAGE_MAPPING=NO build -quiet
size=$(xcrun size "$products/Build/Products/Release-iphoneos/Pushroute.o" | awk 'NR == 2 { print $5 }')
echo "Code and data: $size bytes, limit $LIMIT"
[ "$size" -le "$LIMIT" ] || { echo "::error::The SDK's code and data are $size bytes, over the limit of $LIMIT"; exit 1; }
