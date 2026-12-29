#!/usr/bin/env python3
"""Finds Swift packages and decides what CI has to run (issue #77).

Nothing here is listed by hand except one short rule below (which package must run alone). A new package under
Packages/ or Tools/ is picked up automatically. A package that cannot build on Linux says so itself with the line
`// ci: apple-only` in its Package.swift; every other package is built and tested on Linux, so a forgotten marker
fails loudly on Linux instead of a package silently never being tested there.

  scripts/packages.py list [--platform macos|linux]   package paths, dependencies first
  scripts/packages.py deps                            direct local dependencies of every package
  scripts/packages.py plan [--base REF | --files F | --all] [--skip-ios]
                                                      what CI should run, as key=value lines (for $GITHUB_OUTPUT)

`plan` takes the changed files from `git diff --name-only --no-renames REF...HEAD` (default origin/main), from a file
(`--files -` is stdin), or runs everything with `--all` (push to main).
"""

import argparse
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Marker in Package.swift of a package that does not build on Linux (AppKit, UIKit, WebKit, SwiftUI, ...). Detecting
# the imports instead does not work: EditorKit imports AppKit/UIKit behind `#if canImport` and does run on Linux.
APPLE_ONLY_MARKER = re.compile(r"^\s*//\s*ci:\s*apple-only\b", re.MULTILINE)

# Tests that are sensitive to load (timing, UI) run at the very end, on their own.
RUN_LAST = ["SharedUI"]

# A file named `*+iOS.swift` whose code is all inside one of these (spaces removed) concerns only the iOS build.
IOS_ONLY_CONDITIONS = {"os(iOS)", "canImport(UIKit)&&!canImport(AppKit)"}

# Changes anywhere in these paths mean "run everything".
GLOBAL_PREFIXES = (".github/workflows/", "scripts/", "Makefile", "Fixtures/", ".swiftlint.yml", ".swift-format")
# Changes that touch nothing built or tested.
IGNORED_PREFIXES = ("docs/", "Prototypes/", ".github/ISSUE_TEMPLATE/", ".github/pull_request_template.md", ".gitignore")
KNOWN_PREFIXES = ("Packages/", "Tools/", "Apps/", "Web/", "Brand/", "Config/")
# On main (`--all-unless-light`) a push of nothing but these runs nothing: the logo, images and texts. They passed as a
# pull request, and the next push of code runs everything anyway.
LIGHT_PREFIXES = IGNORED_PREFIXES + ("Brand/",)
# Markdown here is test input (sample vault, golden notes, bundled texts), not documentation.
MARKDOWN_DATA = ("Fixtures/", "Web/", "/Tests/", "/Resources/")


def light(path):
    """A file whose change needs no build: documentation, brand images, the image assets of the apps."""
    if path.startswith(LIGHT_PREFIXES) or ".xcassets/" in path:
        return True
    return path.endswith(".md") and not any(part in "/" + path for part in MARKDOWN_DATA)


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


def apple_only(path):
    """True if the package's Package.swift carries the `// ci: apple-only` marker."""
    with open(os.path.join(ROOT, path, "Package.swift"), encoding="utf-8") as f:
        return bool(APPLE_ONLY_MARKER.search(f.read()))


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
    """macOS tests Packages/*; Linux builds and tests everything without the apple-only marker, tools included."""
    if platform == "linux":
        names = [p for p in deps if not apple_only(p)]
    else:
        names = [p for p in deps if p.startswith("Packages/")]
    return ordered(names, deps)


def project_packages():
    """Package name -> repo-relative path, from the `packages:` section of project.yml (no YAML library)."""
    result, in_section, name = {}, False, None
    with open(os.path.join(ROOT, "project.yml"), encoding="utf-8") as f:
        for line in f:
            if re.match(r"^packages:\s*$", line):
                in_section = True
                continue
            if in_section and re.match(r"^\S", line):
                in_section = False
            if not in_section:
                continue
            m = re.match(r"^  ([\w.-]+):\s*$", line)
            if m:
                name = m.group(1)
                continue
            m = re.match(r"^    path:\s*(\S+)", line)
            if m and name:
                result[name] = os.path.normpath(m.group(1).strip("\"'"))
    return result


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
            m = re.match(r"^      - (?:path:\s*)?(.+)$", line)
            if m and section == "sources":
                targets[current]["sources"].append(m.group(1).strip().strip("\"'"))
    return targets


def changed_files(args):
    """Changed files, or None when they cannot be determined (the caller then runs everything)."""
    if args.files:
        stream = sys.stdin if args.files == "-" else open(args.files, encoding="utf-8")
        return [line.strip() for line in stream if line.strip()]
    result = subprocess.run(["git", "diff", "--name-only", "--no-renames", f"{args.base}...HEAD"], cwd=ROOT,
                            capture_output=True, text=True)
    if result.returncode != 0:  # unknown base, no merge base, shallow clone: never guess "nothing changed"
        print(f"warning: git diff {args.base}...HEAD failed, running everything: {result.stderr.strip()}",
              file=sys.stderr)
        return None
    return [line for line in result.stdout.splitlines() if line]


def git_output(*args):
    """Standard output of git as bytes, or None when the command fails."""
    result = subprocess.run(["git", *args], cwd=ROOT, capture_output=True)
    return result.stdout if result.returncode == 0 else None


def file_versions(path, base):
    """Texts of a changed file before and after `git diff base...HEAD` (only the versions that exist), or None
    when they cannot be read."""
    merge_base = git_output("merge-base", base, "HEAD")
    if merge_base is None:
        return None
    versions = []
    for ref in (merge_base.decode().strip(), "HEAD"):
        listed = git_output("ls-tree", ref, "--", path)  # empty: the file does not exist there
        if listed is None:
            return None
        if listed:
            content = git_output("show", f"{ref}:{path}")
            if content is None:
                return None
            try:
                versions.append(content.decode("utf-8"))
            except UnicodeDecodeError:
                return None
    return versions or None


def ios_only_code(text):
    """True if all code of a Swift file is inside a condition that is false on macOS and Linux.

    Only comment lines and blank lines may be outside. Block comments, multiline strings and multiline regex
    literals could hide or fake a directive, so a file with any of them is not proven."""
    if any(marker in text for marker in ("/*", '"""', "#/")):
        return False
    depth, closed = 0, False
    for line in re.split(r"\r\n|\r|\n", text):
        code = line.strip()
        if not code or code.startswith("//"):
            continue
        if closed:
            return False
        directive = re.match(r"#(if|elseif|else|endif)\b(.*)", code)
        kind = directive.group(1) if directive else None
        if depth == 0:  # the first line of code has to open the condition
            condition = re.sub(r"\s+", "", directive.group(2).split("//")[0]) if kind == "if" else None
            if condition not in IOS_ONLY_CONDITIONS:
                return False
            depth = 1
        elif kind == "if":
            depth += 1
        elif kind == "endif":
            depth -= 1
            closed = depth == 0
        elif kind and depth == 1:  # `#else` or `#elseif` of the outer condition is code for other platforms
            return False
    return closed


def ios_only_file(path, args):
    """A source file of a package that compiles to nothing outside iOS, both before and after the change. It is
    proven by its name and its content; with `--files` the content is unknown, so nothing is proven."""
    parts = path.split("/")
    if args.files or not (len(parts) > 3 and parts[0] == "Packages" and parts[2] == "Sources"
                          and path.endswith("+iOS.swift")):
        return False
    versions = file_versions(path, args.base)
    return versions is not None and all(ios_only_code(v) for v in versions)


def flag(value):
    return "true" if value else "false"


APP_TARGETS = ("Note62-macOS", "Note62-macOS-Direct", "Note62-iOS")


def concerns_every_app(path, targets):
    """A file that may be part of any app: a source of another target (an extension or a helper, which is compiled only
    inside the app that contains it), or a file under Apps/ that no app takes its sources from (a shared folder)."""
    def in_sources(names):
        return any((path + "/").startswith(s.rstrip("/") + "/") for n in names for s in targets[n]["sources"])

    return in_sources(set(targets) - set(APP_TARGETS)) or (
        path.startswith("Apps/") and not in_sources(set(targets) & set(APP_TARGETS)))


def concerns_compile(path, targets):
    """A file whose change the quick compile of a pull request looks at: Swift code for Apple platforms, the project
    and the workflow itself. Of the tools only those that are a target of the project, the others are built on Linux."""
    return path in ("project.yml", ".github/workflows/ci.yml") or (
        path.endswith(".swift") and (path.startswith(("Apps/", "Packages/")) or concerns_every_app(path, targets)))


def compile_plan(args, files, deps, targets, ios_only_of):
    """What the macOS compile jobs of a pull request build, a subset of the full run: the changed packages and
    those that depend on them, and the apps only when their own files, SharedUI or iOS-only code changed. A change
    deeper down reaches the apps in the full run; building them each time would take too long here."""
    out = {"compile_packages": "", "compile_macos": False, "compile_macos_direct": False, "compile_ios": False}
    if files is not None:
        files = [f for f in files if concerns_compile(f, targets)]
    everything = files is None or ".github/workflows/ci.yml" in files
    files = files or []
    touched = {"/".join(f.split("/")[:2]) for f in files if f.startswith("Packages/")}
    if not touched <= set(deps):  # a deleted package: its consumers are unknown
        everything = True
    ios_only = ios_only_of(touched)
    chosen = set(deps) if everything else closure_up(touched - ios_only, deps)
    out["compile_packages"] = " ".join(p for p in platform_packages("macos", deps) if p in chosen)

    all_apps = everything or "project.yml" in files or "Packages/SharedUI" in touched - ios_only or any(
        concerns_every_app(f, targets) for f in files)
    for key, target in (("compile_macos", "Note62-macOS"), ("compile_macos_direct", "Note62-macOS-Direct"),
                        ("compile_ios", "Note62-iOS")):
        folders = tuple(s.rstrip("/") + "/" for s in targets[target]["sources"])
        out[key] = all_apps or not folders or any(f.startswith(folders) for f in files)
    out["compile_ios"] = (out["compile_ios"] or bool(ios_only)) and not args.skip_ios
    out["compile_apps"] = out["compile_macos"] or out["compile_macos_direct"] or out["compile_ios"]
    return {k: v if isinstance(v, str) else flag(v) for k, v in out.items()}


def plan(args):
    deps = graph()
    mac_all = platform_packages("macos", deps)
    linux_all = platform_packages("linux", deps)
    targets = project_targets()
    package_paths = project_packages()

    files = [] if args.all else changed_files(args)
    if args.all_unless_light:
        # Nothing at all when every file is light, everything otherwise (also when the diff cannot be made).
        files = [] if files and all(light(f) for f in files) else None
        if files == []:
            print("only light files changed: nothing to run", file=sys.stderr)
    changed = None if args.all else files  # for the quick compile
    if args.all or files is None:
        files, everything = [], True
    else:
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
        elif len(parts) > 2 and parts[0] in ("Packages", "Tools"):
            # A package that is not in the current graph was deleted or lost its manifest:
            # its consumers are unknown from here, so be safe and run everything.
            everything = True

    def used_by(target):
        """The packages a target depends on, also indirectly."""
        names = targets[target]["packages"]
        return closure_down({package_paths.get(n, f"Packages/{n}") for n in names}, deps)

    # Packages of the iOS app where only iOS-only code changed: they concern the iOS build and lint, nothing else.
    def ios_only_of(candidates):
        return {p for p in candidates & used_by("Note62-iOS")
                if all(ios_only_file(f, args) for f in files if f.startswith(p + "/"))}

    ios_only = ios_only_of(touched)
    touched -= ios_only
    if any(f.startswith("Web/") for f in files) and "Packages/PreviewKit" in deps:
        touched.add("Packages/PreviewKit")  # the preview bundle is built from Web/ and tested in PreviewKit
        ios_only.discard("Packages/PreviewKit")
    affected = set(deps) if everything else closure_up(touched, deps)

    mac_packages = [p for p in mac_all if p in affected]
    linux_packages = [p for p in linux_all if p in affected]

    # An extension or a shared folder could be part of any app, so it rebuilds all of them.
    orphan_apps = any(concerns_every_app(f, targets) for f in files)

    def app_changed(target, changed_packages):
        """Its sources, project settings, or a package it depends on (also indirectly)."""
        if everything or orphan_apps:
            return True
        t = targets[target]
        if not t["sources"]:  # project.yml in a shape this parser does not know: do not guess
            return True
        if changed_packages & used_by(target):
            return True
        folders = tuple(s.rstrip("/") + "/" for s in t["sources"])
        return any(f.startswith(folders) or f == "project.yml" or f.startswith(("Config/", "Brand/"))
                   for f in files)

    build_macos = app_changed("Note62-macOS", touched)
    build_macos_direct = app_changed("Note62-macOS-Direct", touched)
    # The iOS build can be switched off (`--skip-ios`, see BUILD_IOS in ci.yml): then it never runs and by itself
    # does not make the macOS job run.
    build_ios = app_changed("Note62-iOS", touched | ios_only) and not args.skip_ios
    web = everything or any(f.startswith("Web/") for f in files) or (
        "Packages/PreviewKit" not in ios_only and any(f.startswith("Packages/PreviewKit/") for f in files))
    swift_files = any(f.endswith(".swift") and f.startswith(("Apps/", "Packages/", "Tools/")) for f in files)
    lint = everything or swift_files
    # The Docker image of note62d is built when the tool or something it depends on changes (issue #76).
    image = "Tools/note62d" in affected
    sync = everything or "Packages/SyncKit" in affected or any(f.startswith("Prototypes/WebDAV/") for f in files)

    out = {
        "run_macos": flag(everything or build_macos or build_macos_direct or build_ios or web or lint or mac_packages),
        "macos_packages": " ".join(mac_packages),
        "build_macos": flag(build_macos),
        "build_macos_direct": flag(build_macos_direct),
        "build_ios": flag(build_ios),
        "web": flag(web),
        "lint": flag(lint),
        "run_linux": flag(bool(linux_packages)),
        "linux_packages": " ".join(linux_packages),
        "run_sync_integration": flag(sync),
        "build_note62d_image": flag(image),
        **compile_plan(args, changed, deps, targets, ios_only_of),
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
    pl.add_argument("--skip-ios", action="store_true", help="never build the iOS app (BUILD_IOS=false in ci.yml)")
    pl.add_argument("--all-unless-light", action="store_true",
                    help="nothing when only light files changed against --base, else everything (push to main)")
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
