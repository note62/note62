#!/usr/bin/env python3
"""Tests of changed_files() in scripts/packages.py: `python3 scripts/test-packages-changed.py`. No network."""
import argparse
import os
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import packages  # noqa: E402


class ChangedFilesTests(unittest.TestCase):
    def git(self, root, *args):
        subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false",
                        "-c", "core.hooksPath=/dev/null", *args], cwd=root,
                       check=True, capture_output=True)

    def test_rename_reports_source_and_destination(self):
        with tempfile.TemporaryDirectory() as root:
            self.git(root, "init", "-q", "-b", "main")
            os.makedirs(os.path.join(root, "Packages/VaultKit"))
            os.makedirs(os.path.join(root, "Prototypes/Archive"))
            body = "".join(f"line {i}\n" for i in range(40))
            with open(os.path.join(root, "Packages/VaultKit/Move.swift"), "w", encoding="utf-8") as f:
                f.write(body)
            self.git(root, "add", "-A")
            self.git(root, "commit", "-q", "-m", "base")
            self.git(root, "mv", "Packages/VaultKit/Move.swift", "Prototypes/Archive/Move.swift")
            self.git(root, "commit", "-q", "-m", "move")
            original = packages.ROOT
            packages.ROOT = root
            # Renames detected whatever the configuration of the developer says (`diff.renames`).
            saved = {k: os.environ.get(k) for k in ("GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0")}
            os.environ.update(GIT_CONFIG_COUNT="1", GIT_CONFIG_KEY_0="diff.renames", GIT_CONFIG_VALUE_0="true")
            try:
                files = packages.changed_files(argparse.Namespace(files=None, base="HEAD~1"))
            finally:
                packages.ROOT = original
                for key, value in saved.items():
                    if value is None:
                        os.environ.pop(key, None)
                    else:
                        os.environ[key] = value
            self.assertEqual(sorted(files), ["Packages/VaultKit/Move.swift", "Prototypes/Archive/Move.swift"])


if __name__ == "__main__":
    unittest.main()
