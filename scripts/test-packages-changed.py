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


class LightTests(unittest.TestCase):
    def plan(self, files, unless_light=True, skip_ios=False):
        args = argparse.Namespace(all=False, all_unless_light=unless_light, files="-", base="origin/main",
                                  skip_ios=skip_ios)
        saved = sys.stdin, sys.stdout
        sys.stdin = __import__("io").StringIO("".join(f + "\n" for f in files))
        sys.stdout = out = __import__("io").StringIO()
        try:
            packages.plan(args)
        finally:
            sys.stdin, sys.stdout = saved
        return dict(line.split("=", 1) for line in out.getvalue().splitlines() if "=" in line)

    def test_only_light_files_run_nothing(self):
        result = self.plan(["Brand/logo.svg", "docs/README.md", "Apps/Note62-macOS/Assets.xcassets/AppIcon/a.png"])
        self.assertEqual(result["run_macos"], "false")
        self.assertEqual(result["run_linux"], "false")

    def test_a_code_file_runs_everything(self):
        result = self.plan(["Brand/logo.svg", "Packages/VaultKit/Sources/VaultKit/Vault.swift"])
        self.assertEqual(result["run_macos"], "true")
        self.assertEqual(result["build_macos"], "true")
        self.assertNotEqual(result["linux_packages"], "")

    def test_markdown_test_data_runs_everything(self):
        for path in ["Fixtures/SampleVault/format/Tagy.md", "Packages/MarkdownKit/Tests/MarkdownKitTests/a.md"]:
            self.assertEqual(self.plan(["docs/README.md", path])["run_macos"], "true", path)

    def test_a_readme_is_light(self):
        self.assertEqual(self.plan(["README.md", "Packages/VaultKit/README.md"])["run_macos"], "false")

    def test_skip_ios_never_builds_ios(self):
        result = self.plan(["project.yml"], skip_ios=True)
        self.assertEqual(result["build_ios"], "false")
        self.assertEqual(result["build_macos"], "true")
        self.assertEqual(self.plan(["project.yml"])["build_ios"], "true")

    def test_skip_ios_alone_does_not_run_macos(self):
        result = self.plan(["Apps/Note62-iOS/App.swift"], unless_light=False, skip_ios=True)
        self.assertEqual(result["build_ios"], "false")
        self.assertEqual(result["build_macos"], "false")

    def test_a_leaf_package_runs_only_itself_and_dependants(self):
        result = self.plan(["Packages/SharedUI/Sources/SharedUI/A.swift"], unless_light=False)
        self.assertEqual(result["macos_packages"], "Packages/SharedUI")

    def test_a_base_package_runs_its_dependants(self):
        result = self.plan(["Packages/VaultKit/Sources/VaultKit/A.swift"], unless_light=False)
        self.assertIn("Packages/VaultKit", result["macos_packages"])
        self.assertGreater(len(result["macos_packages"].split()), 3)

    def test_ci_scripts_and_makefile_run_everything(self):
        every = len(self.plan([])["macos_packages"].split())
        for path in [".github/workflows/ci.yml", "scripts/packages.py", "Makefile"]:
            self.assertEqual(len(self.plan([path], unless_light=False)["macos_packages"].split()), every, path)

    def test_no_files_run_everything(self):
        self.assertEqual(self.plan([])["build_macos"], "true")


if __name__ == "__main__":
    unittest.main()
