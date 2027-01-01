#!/usr/bin/env python3
"""The version of a release, and its tag. For Swift Package Manager the tag `X.Y.Z` is the publication, and it is never moved.

  release.py last          the highest version published, or nothing
  release.py next          the version of the next release
  release.py check         every file of the repository says the same version
  release.py write X.Y.Z   writes the version in those files, and its section in CHANGELOG.md
  release.py tag           commits that on top of HEAD and tags it, here only: the workflow pushes the tag. It prints the tag, or
                           nothing when a release already has this commit

The version is the one of `Pushroute.podspec` while it has no tag, and after that the next patch. A person raises the major or the
minor with `release.py write X.Y.0`, in a pull request. Fetch the tags first.
"""
import datetime
import os
import re
import subprocess
import sys

NUMBER = r"\d+\.\d+\.\d+"
# Where the version is written: the file, and what goes before and after it.
PODSPEC = ("Pushroute.podspec", r"^  s\.version = '", "'")
PLACES = [
    PODSPEC,
    ("PushrouteCalls.podspec", *PODSPEC[1:]),
    ("Sources/Pushroute/PushServer.swift", r'static let version = "', '"'),
    ("README.md", r'pushroute-ios\.git", from: "', '"'),
    ("docs/guide.md", r'pushroute-ios\.git", from: "', '"'),
    ("docs/guide.md", r"`pushroute-ios/", "`"),
]


def git(*arguments):
    return subprocess.run(["git", *arguments], check=True, stdout=subprocess.PIPE, text=True).stdout.strip()


def number(version):
    return tuple(int(part) for part in version.split("."))


def text(version):
    return ".".join(map(str, version))


def published():
    return sorted(number(tag) for tag in git("tag", "--list").split() if re.fullmatch(NUMBER, tag))


def read(path):
    with open(path, encoding="utf-8") as file:
        return file.read()


def save(path, content):
    with open(path, "w", encoding="utf-8") as file:
        file.write(content)


def written(place=PODSPEC):
    path, before, after = place
    found = re.findall(f"{before}({NUMBER}){after}", read(path), re.M)
    if len(found) != 1:
        sys.exit(f"{path}: the version is there {len(found)} times, and not once, after {before}")
    return found[0]


def check():
    versions = {f"{place[0]}: {written(place)}" for place in PLACES}
    if len({line.split(": ")[1] for line in versions}) > 1:
        sys.exit("the files do not say the same version:\n" + "\n".join(sorted(versions)))


def next_version():
    mine, tags = number(written()), published()
    if tags and mine[:2] < tags[-1][:2]:
        sys.exit(f"the version went back: the files say {text(mine)}, and {text(tags[-1])} is published")
    line = [tag for tag in tags if tag[:2] == mine[:2]]
    return text(mine if not line or mine > line[-1] else (*mine[:2], line[-1][2] + 1))


def write(version):
    if not re.fullmatch(NUMBER, version):
        sys.exit(f"not a version: {version}")
    before = written()
    for path, start, end in PLACES:
        save(path, re.sub(f"({start}){NUMBER}({end})", rf"\g<1>{version}\g<2>", read(path), flags=re.M))
    changes = read("CHANGELOG.md")
    if re.search(rf"^## {re.escape(version)}( |$)", changes, re.M):
        return
    parts = re.split(r"^## Unreleased\n", changes, flags=re.M)
    if len(parts) != 2:
        sys.exit("CHANGELOG.md has no section '## Unreleased', or more than one")
    today = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
    # The section of a patch is not on main: what is under "Unreleased" there may have been in the patches before this one.
    news = re.split(r"^## ", parts[1], maxsplit=1, flags=re.M)[0].strip()
    # The files may say the next version already, before its section has a date: that is nothing to count from.
    since = f"\nEverything since {before}.\n" if version != before and number(version)[:2] == number(before)[:2] else ""
    since = since if news else f"\nNo change to the calls was noted since {before}.\n"
    save("CHANGELOG.md", f"{parts[0]}## Unreleased\n\n## {version} - {today}\n{since}{parts[1]}")


def tag():
    check()
    if git("status", "--porcelain", "--untracked-files=no"):
        sys.exit("there are changes that are not committed")
    # Run again, or an older commit than the last release.
    having = [one for one in git("tag", "--contains", "HEAD").split() if re.fullmatch(NUMBER, one)]
    if having:
        print(f"already published, in {min(having, key=number)}", file=sys.stderr)
        return
    version = next_version()
    write(version)
    check()
    if git("status", "--porcelain", "--untracked-files=no"):
        git("commit", "--quiet", "--all", "--message", f"release: {version}")
    # It fails, and moves nothing, when the tag exists.
    git("tag", "--annotate", version, "--message", version)
    print(version)


def main(arguments):
    os.chdir(os.environ.get("RELEASE_ROOT") or os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    if arguments == ["last"]:
        print(text(published()[-1]) if published() else "")
    elif arguments == ["next"]:
        print(next_version())
    elif arguments == ["check"]:
        check()
    elif len(arguments) == 2 and arguments[0] == "write":
        write(arguments[1])
    elif arguments == ["tag"]:
        tag()
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
