#!/usr/bin/env python3
"""Finds Swift packages and decides what CI has to run (issue #77).

Nothing here is listed by hand except two short rules below: which packages do not build on Linux and which
packages must not share a time with others. A new package under Packages/ or Tools/ is picked up automatically.

  scripts/packages.py list [--platform macos|linux]   package paths, dependencies first
  scripts/packages.py deps                            direct local dependencies of every package
  scripts/packages.py plan [--base REF | --files F | --all]
                                                      what CI should run, as key=value lines (for $GITHUB_OUTPUT)

`plan` takes the changed files from `git diff --name-only REF...HEAD` (default origin/main), from a file
(`--files -` is stdin), or runs everything with `--all` (push to main).
"""

import argparse
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Apple-only packages (AppKit, UIKit, WebKit, SwiftUI) plus the empty placeholders AgentKit and IntelligenceKit,
# which were never part of the Linux job. Everything else under Packages/ and Tools/ runs on Linux.
LINUX_EXCLUDED = {"AgentKit", "IntelligenceKit", "PreviewKit", "SharedUI", "ThemeKit"}

# Tests that are sensitive to load (timing, UI) run at the very end, on their own.
RUN_LAST = ["SharedUI"]

# Changes anywhere in these paths mean "run everything".
GLOBAL_PREFIXES = (".github/workflows/", "scripts/", "Makefile", "Fixtures/", ".swiftlint.yml", ".swift-format")
# Changes that touch nothing built or tested.
IGNORED_PREFIXES = ("docs/", "Prototypes/", ".github/ISSUE_TEMPLATE/", ".github/pull_request_template.md", ".gitignore")
KNOWN_PREFIXES = ("Packages/", "Tools/", "Apps/", "Web/", "Brand/", "Config/")


def roots():
    """All SwiftPM roots: Packages/* and Tools/* that have a Package.swift."""
    found = []
    for group in ("Packages", "Tools"):
        base = os.path.join(ROOT, group)
        if not os.path.isdir(base):
            continue
        for name in sorted(os.listdir(base)):
            if os.path.isfile(os.path.join(base, name, "Package.swift")):
                found.append(f"{group}/{name}")
    return found


def local_deps(path):
    """Direct dependencies given as `.package(path: "...")`, as repo-relative paths."""
    with open(os.path.join(ROOT, path, "Package.swift"), encoding="utf-8") as f:
        text = f.read()
    text = re.sub(r"//[^\n]*", "", text)
    result = []
    for rel in re.findall(r'\.package\(\s*(?:name:\s*"[^"]*",\s*)?path:\s*"([^"]+)"', text):
        dep = os.path.normpath(os.path.join(path, rel))
        if os.path.isfile(os.path.join(ROOT, dep, "Package.swift")):
            result.append(dep)
    return result


def graph():
    return {p: local_deps(p) for p in roots()}


def closure_up(seed, deps):
    """The seed packages plus everything that depends on them, directly or not."""
    result = set(seed)
    changed = True
    while changed:
        changed = False
        for pkg, ds in deps.items():
            if pkg not in result and any(d in result for d in ds):
                result.add(pkg)
                changed = True
    return result


def closure_down(seed, deps):
    """The packages plus everything they depend on."""
    result, stack = set(), list(seed)
    while stack:
        p = stack.pop()
        if p in result or p not in deps:
            continue
        result.add(p)
        stack.extend(deps[p])
    return result


def ordered(selection, deps):
    """Dependencies first, ties alphabetical, RUN_LAST packages at the end."""
    remaining = set(selection)
    out = []
    while remaining:
        ready = sorted(p for p in remaining if not any(d in remaining for d in deps[p]))
        if not ready:
            sys.exit("dependency cycle in: " + ", ".join(sorted(remaining)))
        out.append(ready[0])
        remaining.discard(ready[0])
    last = [p for p in out if os.path.basename(p) in RUN_LAST]
    for p in last:
        if any(p in ds for ds in deps.values()):
            sys.exit(f"{p} is in RUN_LAST but another package depends on it")
    return [p for p in out if p not in last] + last


def platform_packages(platform, deps):
    """macOS tests Packages/*; Linux builds and tests everything except LINUX_EXCLUDED, tools included."""
    if platform == "linux":
        names = [p for p in deps if os.path.basename(p) not in LINUX_EXCLUDED]
    else:
        names = [p for p in deps if p.startswith("Packages/")]
    return ordered(names, deps)


def project_targets():
    """Per XcodeGen target: source folders and package names (a small parse of project.yml, no YAML library)."""
    targets, current, section = {}, None, None
    in_targets = False
    with open(os.path.join(ROOT, "project.yml"), encoding="utf-8") as f:
        for line in f:
            if re.match(r"^targets:\s*$", line):
                in_targets = True
                continue
            if in_targets and re.match(r"^\S", line):
                in_targets = False
            if not in_targets:
                continue
            m = re.match(r"^  ([\w.-]+):\s*$", line)
            if m:
                current, section = m.group(1), None
                targets[current] = {"sources": [], "packages": []}
                continue
            if current is None:
                continue
            m = re.match(r"^    (\w+):", line)
            if m:
                section = m.group(1)
                continue
            m = re.match(r"^      - package:\s*(\S+)", line)
            if m and section == "dependencies":
                targets[current]["packages"].append(m.group(1))
                continue
            m = re.match(r"^      - (.+)$", line)
            if m and section == "sources":
                targets[current]["sources"].append(m.group(1).strip())
    return targets


def changed_files(args):
    if args.files:
        stream = sys.stdin if args.files == "-" else open(args.files, encoding="utf-8")
        return [line.strip() for line in stream if line.strip()]
    out = subprocess.run(["git", "diff", "--name-only", f"{args.base}...HEAD"], cwd=ROOT, check=True,
                         capture_output=True, text=True).stdout
    return [line for line in out.splitlines() if line]


def flag(value):
    return "true" if value else "false"


def plan(args):
    deps = graph()
    mac_all = platform_packages("macos", deps)
    linux_all = platform_packages("linux", deps)
    targets = project_targets()

    if args.all:
        files, everything = [], True
    else:
        files = changed_files(args)
        everything = any(f.startswith(GLOBAL_PREFIXES) for f in files)
        for f in files:  # a file nobody knows about: be safe and run everything
            known = f.startswith(KNOWN_PREFIXES) or f.startswith(IGNORED_PREFIXES) or f == "project.yml"
            if not (known or f.endswith(".md")):
                everything = True

    touched = set()  # packages with changed files
    for f in files:
        parts = f.split("/")
        if len(parts) > 1 and f"{parts[0]}/{parts[1]}" in deps:
            touched.add(f"{parts[0]}/{parts[1]}")
    affected = set(deps) if everything else closure_up(touched, deps)

    mac_packages = [p for p in mac_all if p in affected]
    linux_packages = [p for p in linux_all if p in affected]

    def app_changed(target):
        """Its sources, project settings, or a package it depends on (also indirectly)."""
        if everything:
            return True
        t = targets[target]
        used = closure_down({f"Packages/{n}" for n in t["packages"]}, deps)
        if touched & used:
            return True
        folders = tuple(s.rstrip("/") + "/" for s in t["sources"])
        return any(f.startswith(folders) or f == "project.yml" or f.startswith(("Config/", "Brand/"))
                   for f in files)

    build_macos = app_changed("Note62-macOS")
    build_ios = app_changed("Note62-iOS")
    web = everything or any(f.startswith(("Web/", "Packages/PreviewKit/")) for f in files)
    swift_files = any(f.endswith(".swift") and f.startswith(("Apps/", "Packages/", "Tools/")) for f in files)
    lint = everything or swift_files
    sync = everything or "Packages/SyncKit" in affected or any(f.startswith("Prototypes/WebDAV/") for f in files)

    out = {
        "run_macos": flag(everything or build_macos or build_ios or web or lint or mac_packages),
        "macos_packages": " ".join(mac_packages),
        "build_macos": flag(build_macos),
        "build_ios": flag(build_ios),
        "web": flag(web),
        "lint": flag(lint),
        "run_linux": flag(bool(linux_packages)),
        "linux_packages": " ".join(linux_packages),
        "run_sync_integration": flag(sync),
    }
    for k, v in out.items():
        print(f"{k}={v}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    lst = sub.add_parser("list")
    lst.add_argument("--platform", choices=["macos", "linux"], default="macos")
    sub.add_parser("deps")
    pl = sub.add_parser("plan")
    pl.add_argument("--base", default="origin/main")
    pl.add_argument("--files")
    pl.add_argument("--all", action="store_true")
    args = ap.parse_args()

    if args.cmd == "list":
        print("\n".join(platform_packages(args.platform, graph())))
    elif args.cmd == "deps":
        for pkg, ds in graph().items():
            print(f"{pkg}: {' '.join(ds)}")
    else:
        plan(args)


if __name__ == "__main__":
    main()
