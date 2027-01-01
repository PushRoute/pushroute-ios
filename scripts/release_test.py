#!/usr/bin/env python3
"""Tests of release.py, in a repository of their own: python3 scripts/release_test.py"""
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
FILES = ["Pushroute.podspec", "PushrouteCalls.podspec", "Sources/Pushroute/PushServer.swift", "README.md", "docs/guide.md"]
CHANGELOG = "# Changelog\n\n## Unreleased\n\n### Fixed\n\n- One thing.\n\n## 0.4.0 - 2026-12-21\n\n- Old.\n"


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.folder = pathlib.Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.folder)
        # The real files, so that a change of their form is noticed.
        for name in FILES:
            (self.folder / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ROOT / name, self.folder / name)
        (self.folder / "CHANGELOG.md").write_text(CHANGELOG)
        (self.folder / "scripts").mkdir()
        shutil.copy(ROOT / "scripts/check-changelog.sh", self.folder / "scripts")
        self.git("init", "--quiet", "--initial-branch=main")
        self.release("write", "0.5.0")
        (self.folder / "CHANGELOG.md").write_text(CHANGELOG)
        self.git("add", ".")
        self.git("commit", "--quiet", "--message", "first")
        # As the workflow has it.
        self.git("checkout", "--quiet", "--detach")

    def run_in(self, *command, fails=False):
        # Nothing of the settings of whoever runs it.
        settings = {"GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null", "RELEASE_ROOT": str(self.folder)}
        for who in ("AUTHOR", "COMMITTER"):
            settings |= {f"GIT_{who}_NAME": "test", f"GIT_{who}_EMAIL": "test@example.test"}
        done = subprocess.run(command, cwd=self.folder, env=os.environ | settings, capture_output=True, text=True)
        self.assertEqual(done.returncode != 0, fails, done.stdout + done.stderr)
        return done.stderr if fails else done.stdout.strip()

    def git(self, *arguments):
        return self.run_in("git", *arguments)

    def release(self, *arguments, fails=False):
        return self.run_in(sys.executable, str(ROOT / "scripts/release.py"), *arguments, fails=fails)

    def push(self, name="change"):
        """Somebody merges something: the commits of the releases are never on main."""
        self.git("checkout", "--quiet", "main")
        (self.folder / name).write_text(name)
        self.git("add", name)
        self.git("commit", "--quiet", "--message", name)
        self.git("checkout", "--quiet", "--detach")

    def test_the_first_release_is_the_version_of_the_files(self):
        self.assertEqual(self.release("last"), "")
        self.assertEqual(self.release("next"), "0.5.0")
        self.assertEqual(self.release("tag"), "0.5.0")
        self.assertEqual(self.release("last"), "0.5.0")

    def test_a_version_written_with_its_section_is_tagged_as_it_is(self):
        self.release("write", "0.5.0")
        self.git("commit", "--quiet", "--all", "--message", "0.5.0")
        head = self.git("rev-parse", "HEAD")
        self.assertEqual(self.release("tag"), "0.5.0")
        self.assertEqual(self.git("rev-parse", "0.5.0^{commit}"), head)

    def test_the_next_push_is_the_next_patch_with_its_number_inside(self):
        self.release("tag")
        self.push()
        pushed = self.git("rev-parse", "HEAD")
        self.assertEqual(self.release("tag"), "0.5.1")
        self.assertEqual(self.git("rev-parse", "0.5.1^{commit}^"), pushed)
        self.assertIn("s.version = '0.5.1'", self.git("show", "0.5.1:Pushroute.podspec"))
        self.assertIn('static let version = "0.5.1"', self.git("show", "0.5.1:Sources/Pushroute/PushServer.swift"))
        self.assertIn('from: "0.5.1"', self.git("show", "0.5.1:README.md"))
        changes = self.git("show", "0.5.1:CHANGELOG.md")
        self.assertRegex(changes, r"## Unreleased\n\n## 0\.5\.1 - \d{4}-\d\d-\d\d\n\nEverything since 0\.5\.0\.\n\n### Fixed\n\n- One thing\.\n\n## 0\.4\.0")
        self.assertEqual(self.git("tag", "--list", "--format=%(objecttype)", "0.5.1"), "tag")
        # Main has not moved, and the release after it counts from the tags.
        self.push("another")
        self.assertIn("s.version = '0.5.0'", (self.folder / "Pushroute.podspec").read_text())
        self.assertEqual(self.release("tag"), "0.5.2")
        self.run_in("sh", "scripts/check-changelog.sh")

    def test_a_raised_minor_is_that_one(self):
        self.release("tag")
        self.push()
        self.release("tag")
        self.git("checkout", "--quiet", "main")
        self.release("write", "0.6.0")
        self.assertNotIn("Everything since", (self.folder / "CHANGELOG.md").read_text())
        self.git("commit", "--quiet", "--all", "--message", "0.6.0")
        self.assertEqual(self.release("tag"), "0.6.0")
        self.push("another")
        self.assertEqual(self.release("tag"), "0.6.1")

    def test_files_that_say_the_next_version_already_get_its_date(self):
        self.release("tag")
        self.git("checkout", "--quiet", "main")
        for name in FILES:
            (self.folder / name).write_text((self.folder / name).read_text().replace("0.5.0", "0.6.0"))
        self.git("commit", "--quiet", "--all", "--message", "0.6.0, not published yet")
        self.assertEqual(self.release("next"), "0.6.0")
        self.release("write", "0.6.0")
        self.assertRegex((self.folder / "CHANGELOG.md").read_text(), r"## Unreleased\n\n## 0\.6\.0 - \d{4}-\d\d-\d\d\n\n### Fixed\n")
        self.git("commit", "--quiet", "--all", "--message", "0.6.0")
        self.assertEqual(self.release("tag"), "0.6.0")

    def test_run_twice_it_publishes_once(self):
        self.push()
        pushed = self.git("rev-parse", "HEAD")
        self.release("tag")
        tagged = self.git("rev-parse", "0.5.0")
        self.git("checkout", "--quiet", "--detach", pushed)
        self.assertEqual(self.release("tag"), "")
        self.assertEqual(self.git("tag", "--list"), "0.5.0")
        self.assertEqual(self.git("rev-parse", "0.5.0"), tagged)

    def test_an_older_commit_run_again_after_a_newer_release_publishes_nothing(self):
        self.push("one")
        older = self.git("rev-parse", "HEAD")
        self.push("two")
        self.release("tag")
        self.git("checkout", "--quiet", "--detach", older)
        self.assertEqual(self.release("tag"), "")

    def test_the_highest_tag_counts_and_not_the_last_made_nor_other_tags(self):
        for tag in ["0.5.10", "0.4.0", "0.5.9", "0.5.2", "v0.5.30", "0.5.40-beta", "nightly"]:
            self.git("tag", tag)
        self.assertEqual(self.release("last"), "0.5.10")
        self.assertEqual(self.release("next"), "0.5.11")

    def test_a_version_that_went_back_is_refused(self):
        self.git("tag", "0.6.0")
        self.assertIn("went back", self.release("next", fails=True))

    def test_files_that_disagree_publish_nothing(self):
        podspec = self.folder / "Pushroute.podspec"
        podspec.write_text(re.sub("'0.5.0'", "'0.5.7'", podspec.read_text()))
        self.git("commit", "--quiet", "--all", "--message", "by hand")
        self.assertIn("the same version", self.release("tag", fails=True))
        self.assertEqual(self.git("tag", "--list"), "")


if __name__ == "__main__":
    unittest.main()
