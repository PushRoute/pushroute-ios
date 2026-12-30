# Security

**Report a vulnerability in private**, never in an issue, a pull request or a discussion:

- [Report it on GitHub](https://github.com/PushRoute/pushroute-ios/security/advisories/new) (Security tab, "Report a vulnerability"), or
- write to support@pushroute.dev with "Security" in the subject.

Say what an attacker can do, how to do it, and the version. Leave out real people's data and working keys: if a key leaked, revoke it
first.

## What happens then

1. A maintainer answers in the same private place, and says whether it is confirmed.
2. The fix is written in private, and tested like any other change.
3. A new version is published with it, and then the advisory, with your name if you want it there.

Please do not make it public before the fix is out.

## Which versions get fixes

The latest release. A problem of the platform itself, and not only of this SDK, is reported in the same way.

## What protects the project

- CodeQL reads the code, the scripts and the workflows on each pull request and every week.
- Every action of a workflow is fixed to a full commit, and a new dependency with a known vulnerability is refused.
- Tags of versions cannot be moved or deleted.
- The package has no third-party dependencies.
