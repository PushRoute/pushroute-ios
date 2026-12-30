# Contributing

Thank you. A bug report with steps is worth as much as code. For anything larger than a fix, open an issue first, so that nobody works on
something that will not be merged. Vulnerabilities: [SECURITY.md](SECURITY.md).

## Setting up

A Mac with Xcode 16 or later. Nothing else: the package has no dependencies.

```
git clone https://github.com/PushRoute/pushroute-ios.git
cd pushroute-ios
swift test
```

If `swift` says it cannot find XCTest, the command line tools are selected and not Xcode: put
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` before each command.

## Checks

CI runs these (`.github/workflows/test.yml`), and they have to pass:

```
swift build
swift test
xcodebuild -scheme Pushroute -destination 'generic/platform=iOS Simulator' build-for-testing
xcodebuild -scheme Pushroute -destination 'generic/platform=iOS Simulator' build SWIFT_VERSION=6
xcodebuild -project Example/PushExample.xcodeproj -scheme PushExample -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

On a pull request, `.github/workflows/api.yml` also compares the public API with the base branch, and fails when a public call is removed or
changed:

```
swift package diagnose-api-breaking-changes origin/main
```

A change that has to break one says so in its description, and a maintainer adds the label `api-break`. The comparison builds for macOS, so
what is only for UIKit is not compared.

`swift test` runs on macOS, where the code that needs UIKit is left out: the third line compiles it. The tests against a real server are in
the [guide](docs/guide.md#tests).

## A change

1. A branch from `main`: `feat/...`, `fix/...`, `docs/...` or `ci/...`.
2. Commits say what changes: `fix: the package compiles with older Xcode versions`. Types: `feat`, `fix`, `docs`, `test`, `ci`. English, no
   attribution lines.
3. A pull request with its template filled in. Its title becomes the commit on `main`.
4. A maintainer reviews. It is merged, squashed, with every check green.

What you contribute is under the [Apache License 2.0](LICENSE) of the project (its section 5). There is nothing to sign.

## Definition of done

- Every check passes, and what changed has a test.
- An app that already uses the SDK compiles and works without a change.
- A new public call has its doc comment, its line in `CHANGELOG.md` under "Unreleased", its place in the guide, and its form for
  Objective-C. If the Android SDK should have it too, it has an issue there.
- What was not done or not tested is in the pull request, with its issue.

## Releases

A maintainer makes each version once its checks pass.
