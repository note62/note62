#!/usr/bin/env python3
"""Tests of scripts/packages.py (changed files and the plan): `python3 scripts/test-packages-changed.py`. No network."""
import argparse
import io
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

    def compiled(self, *files, skip_ios=False):
        """What the quick compile of a pull request builds: the packages, and the apps (macOS, direct, iOS)."""
        result = self.plan(files, unless_light=False, skip_ios=skip_ios)
        apps = "".join(k for k, v in (("m", "compile_macos"), ("d", "compile_macos_direct"), ("i", "compile_ios"))
                       if result[v] == "true")
        packages_ = [p.split("/")[1] for p in result["compile_packages"].split()]
        self.assertEqual(result["compile"], "true" if apps or packages_ else "false")
        return packages_, apps

    def test_compile_of_a_base_package_leaves_the_apps_out(self):
        names, apps = self.compiled("Packages/VaultKit/Sources/VaultKit/A.swift")
        self.assertEqual((names[0], names[-1], apps), ("VaultKit", "SharedUI", ""))
        self.assertNotIn("ThemeKit", names)

    def test_compile_of_shared_ui_builds_the_apps(self):
        self.assertEqual(self.compiled("Packages/SharedUI/Tests/SharedUITests/A.swift"), (["SharedUI"], "mdi"))

    def test_compile_of_an_app(self):
        self.assertEqual(self.compiled("Apps/Note62-iOS/A.swift"), ([], "i"))
        self.assertEqual(self.compiled("Apps/Note62-iOS/A.swift", skip_ios=True), ([], ""))
        self.assertEqual(self.compiled("Apps/Note62-macOS/A.swift"), ([], "md"))
        self.assertEqual(self.compiled("project.yml"), ([], "mdi"))

    def test_an_extension_builds_the_apps(self):
        for target in set(packages.project_targets()) - set(packages.APP_TARGETS):
            for source in packages.project_targets()[target]["sources"]:
                path = source if source.endswith(".swift") else source + "/A.swift"
                self.assertEqual(self.compiled(path)[1], "mdi", path)
                full = self.plan([path], unless_light=False)
                self.assertEqual([full[k] for k in ("build_macos", "build_macos_direct", "build_ios")],
                                 ["true"] * 3, path)

    def test_compile_of_the_workflow_builds_everything(self):
        names, apps = self.compiled(".github/workflows/ci.yml")
        self.assertEqual((len(names), apps), (len(self.plan([])["macos_packages"].split()), "mdi"))

    def test_compile_ignores_what_is_not_swift_for_apple_platforms(self):
        for path in ["docs/README.md", "Tools/note62d/Sources/note62d/A.swift", "Web/a.ts", "scripts/packages.py",
                     "Fixtures/SampleVault/a.md", "Packages/SharedUI/Sources/SharedUI/Localizable.xcstrings"]:
            self.assertEqual(self.compiled(path), ([], ""), path)

    def test_no_files_run_everything(self):
        self.assertEqual(self.plan([])["build_macos"], "true")


PROJECT_YML = """packages:
  EditorKit:
    path: Packages/EditorKit
  OtherKit:
    path: Packages/OtherKit
targets:
  Note62-macOS:
    sources:
      - path: Apps/Note62-macOS
    dependencies:
      - package: EditorKit
      - package: OtherKit
  Note62-macOS-Direct:
    sources:
      - path: Apps/Note62-macOS
    dependencies:
      - package: EditorKit
  Note62-iOS:
    sources:
      - path: Apps/Note62-iOS
    dependencies:
      - package: EditorKit
"""

VIEW = "Packages/EditorKit/Sources/EditorKit/View+iOS.swift"
UIKIT = "#if canImport(UIKit) && !canImport(AppKit)\n"
WRAPPED = "// A view.\n\n" + UIKIT + "import UIKit\nlet a = 1\n#endif  // UIKit\n"


class IOSOnlyTests(unittest.TestCase):
    """A synthetic repository: EditorKit is used by all apps, OtherKit by the Mac app only."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = directory.name
        original = packages.ROOT
        packages.ROOT = self.root
        self.addCleanup(setattr, packages, "ROOT", original)
        self.git("init", "-q", "-b", "main")
        self.write("project.yml", PROJECT_YML)
        for name in ("EditorKit", "OtherKit"):
            self.write(f"Packages/{name}/Package.swift", "// package\n")

    def git(self, *args):
        ChangedFilesTests.git(self, self.root, *args)

    def write(self, path, text):
        full = os.path.join(self.root, path)
        if text is None:
            os.remove(full)
            return
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w", encoding="utf-8") as f:
            f.write(text)

    def plan(self, before, after, unless_light=False, files=None, base="HEAD~1"):
        """Commits `before`, then `after` (path -> text, None deletes) and plans the last commit."""
        for changes, message in ((before, "before"), (after, "after")):
            for path, text in changes.items():
                self.write(path, text)
            self.git("add", "-A")
            self.git("commit", "-q", "--allow-empty", "-m", message)
        args = argparse.Namespace(all=False, all_unless_light=unless_light, files=files, base=base, skip_ios=False)
        saved = sys.stdin, sys.stdout
        sys.stdin = io.StringIO("".join(f + "\n" for f in after))
        sys.stdout = out = io.StringIO()
        try:
            packages.plan(args)
        finally:
            sys.stdin, sys.stdout = saved
        return dict(line.split("=", 1) for line in out.getvalue().splitlines() if "=" in line)

    def assert_ios_only(self, result):
        expected = {"run_macos": "true", "build_ios": "true", "lint": "true", "build_macos": "false",
                    "build_macos_direct": "false", "macos_packages": "", "run_linux": "false", "linux_packages": "",
                    "web": "false", "run_sync_integration": "false", "build_note62d_image": "false",
                    "compile": "true", "compile_packages": "", "compile_macos": "false",
                    "compile_macos_direct": "false", "compile_ios": "true"}
        self.assertEqual(result, expected)

    def assert_mac_too(self, result):
        self.assertEqual(result["build_macos"], "true")
        self.assertIn("Packages/EditorKit", result["macos_packages"])
        self.assertIn("Packages/EditorKit", result["linux_packages"])

    def test_change_inside_the_condition(self):
        for condition in (UIKIT, "#if os(iOS)\n"):
            text = condition + "let a = 1\n#endif\n"
            self.assert_ios_only(self.plan({VIEW: text}, {VIEW: text.replace("1", "2")}))

    def test_added_and_deleted_file(self):
        self.assert_ios_only(self.plan({}, {VIEW: WRAPPED}))
        self.assert_ios_only(self.plan({}, {VIEW: None}))

    def test_nested_conditions_may_have_an_else(self):
        text = UIKIT + "#if DEBUG\nlet a = 1\n#else\nlet a = 2\n#endif\n#endif\n"
        self.assert_ios_only(self.plan({}, {VIEW: text}))

    def test_code_moved_out_of_the_condition(self):
        self.assert_mac_too(self.plan({VIEW: WRAPPED}, {VIEW: WRAPPED + "let b = 1\n"}))

    def test_code_moved_into_the_condition(self):
        self.assert_mac_too(self.plan({VIEW: "let b = 1\n" + WRAPPED}, {VIEW: WRAPPED}))

    def test_deleted_file_that_was_not_wrapped(self):
        self.assert_mac_too(self.plan({VIEW: "let b = 1\n"}, {VIEW: None}))

    def test_content_that_does_not_prove_it(self):
        for text in [
            "#if canImport(UIKit)\nlet a = 1\n#endif\n",
            "#if os(iOS) || os(macOS)\nlet a = 1\n#endif\n",
            "import Foundation\n" + WRAPPED,
            UIKIT + "let a = 1\n#else\nlet a = 2\n#endif\n",
            UIKIT + "let a = 1\n#elseif os(macOS)\nlet a = 2\n#endif\n",
            UIKIT + "#endif\nlet b = 1\n#if os(iOS)\n#endif\n",
            UIKIT + "let a = 1\n",
            UIKIT + 'let a = """\n#if X\n"""\n#endif\nlet b = 1\n#endif\n',
            UIKIT + "/*\n#if X\n*/\n#endif\nlet b = 1\n/*\n#endif\n*/\n",
            "",
        ]:
            with self.subTest(text=text):
                self.assert_mac_too(self.plan({VIEW: WRAPPED}, {VIEW: text}))

    def test_wrapped_file_with_another_name(self):
        path = "Packages/EditorKit/Sources/EditorKit/View.swift"
        self.assert_mac_too(self.plan({}, {path: WRAPPED}))

    def test_rename_to_the_ios_name(self):
        path = "Packages/EditorKit/Sources/EditorKit/View.swift"
        self.assert_mac_too(self.plan({path: "let b = 1\n"}, {path: None, VIEW: WRAPPED}))

    def test_test_files_are_not_covered(self):
        self.assert_mac_too(self.plan({}, {"Packages/EditorKit/Tests/EditorKitTests/View+iOS.swift": WRAPPED}))

    def test_another_file_of_the_package(self):
        other = "Packages/EditorKit/Sources/EditorKit/Shared.swift"
        self.assert_mac_too(self.plan({}, {VIEW: WRAPPED, other: "let b = 1\n"}))

    def test_another_package_runs_as_before(self):
        result = self.plan({}, {VIEW: WRAPPED, "Packages/OtherKit/Sources/OtherKit/A.swift": "let a = 1\n"})
        self.assertEqual(result["build_ios"], "true")
        self.assertEqual(result["build_macos"], "true")
        self.assertEqual(result["build_macos_direct"], "false")
        self.assertEqual(result["macos_packages"], "Packages/OtherKit")
        self.assertEqual(result["linux_packages"], "Packages/OtherKit")

    def test_package_the_ios_app_does_not_use(self):
        result = self.plan({}, {"Packages/OtherKit/Sources/OtherKit/A+iOS.swift": WRAPPED})
        self.assertEqual(result["macos_packages"], "Packages/OtherKit")

    def test_main_after_a_merge_builds_everything(self):
        self.assert_mac_too(self.plan({}, {VIEW: WRAPPED}, unless_light=True))

    def test_unknown_content_runs_everything(self):
        self.assert_mac_too(self.plan({}, {VIEW: WRAPPED}, files="-"))


if __name__ == "__main__":
    unittest.main()
