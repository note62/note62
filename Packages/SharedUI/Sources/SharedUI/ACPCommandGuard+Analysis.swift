import Foundation
import VaultKit

// What a command does, program by program (docs/08, "Zápis mimo Note62"). See `ACPCommandGuard`.

extension ACPCommandGuard {
    /// Programs that run what they are given, or whose effect depends on what is made at run time.
    private static let opaquePrograms: Set<String> = ["xargs", "eval", "source", ".", "parallel", "patch", "exec"]
    /// Words of the shell that start or join commands: what follows them is a command.
    private static let keywords: Set<String> = ["if", "then", "else", "elif", "do", "while", "until", "!", "time"]
    /// Words of the shell that open a construct the reader does not follow.
    private static let constructs: Set<String> = ["for", "case", "select", "function", "coproc"]
    private static let closers: Set<String> = ["fi", "done", "esac"]
    /// Keywords after which a command runs only sometimes or repeatedly: a `cd` there leaves the folder uncertain.
    private static let conditionals: Set<String> = ["if", "then", "else", "elif", "do", "while", "until"]
    /// Programs that run another one, and the options of each that take a value.
    private static let wrappers: [String: Set<String>] = [
        "env": ["-u", "-C"], "nohup": [], "command": [], "builtin": [],
        "sudo": ["-u", "-g", "-C", "-h", "-p", "-D", "-r", "-t"],
        "doas": ["-u", "-C"], "nice": ["-n"], "timeout": ["-k", "-s"], "caffeinate": ["-t", "-w"], "arch": [],
        "stdbuf": ["-i", "-o", "-e"],
    ]
    private static let interpreters: Set<String> = [
        "python", "python2", "python3", "perl", "ruby", "node", "deno", "bun", "php", "lua", "osascript",
    ]
    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh"]
    private static let findActions: Set<String> = [
        "-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls",
    ]
    /// `git` commands that only record, show or send: their operands are not looked at.
    private static let plainGit: Set<String> = [
        "status", "diff", "log", "show", "add", "commit", "push", "fetch", "branch", "tag", "remote", "rev-parse",
        "rev-list", "blame", "describe", "ls-files", "shortlog", "grep",
    ]
    /// `git` commands that rewrite the working tree wherever it differs: not checked word by word, refused.
    private static let rewritingGit: Set<String> = [
        "clean", "checkout", "reset", "stash", "restore", "switch", "pull", "merge", "rebase", "cherry-pick", "revert",
        "am", "apply", "read-tree", "checkout-index", "worktree", "submodule", "sparse-checkout",
    ]
    /// Options of `git` itself that run or choose a program.
    private static let gitProgramOptions = [
        "--exec-path", "--upload-pack", "--receive-pack", "--git-dir", "--work-tree", "--namespace", "--super-prefix",
    ]
    /// Programs that work on a whole folder at once: a folder operand reaches what is in it.
    private static let bulkPrograms: Set<String> = [
        "rm", "rmdir", "mv", "cp", "rsync", "chmod", "chown", "chgrp", "tar", "zip", "unzip", "ditto", "trash", "shred",
        "srm", "truncate", "ln",
    ]
    /// Of these the last operand is where things go, not what is worked on.
    private static let destinationLast: Set<String> = ["mv", "cp", "rsync", "ln", "ditto"]
    /// Programs whose words are text, not paths (only what they redirect to is).
    private static let textPrograms: Set<String> = ["echo", "printf", "true", "false", "date", "sleep", "test"]
    /// Programs that only read: a glob in their operands is a question of what it matches.
    private static let readingPrograms: Set<String> = [
        "ls", "cat", "head", "tail", "wc", "grep", "egrep", "fgrep", "rg", "tree", "stat", "file", "du", "diff", "less",
        "more", "find",
    ]

    /// `folder` is where the command starts (the one the caller is in): nested scripts and substitutions run there, and
    /// a `cd` inside them stays inside them.
    func check(_ command: String, depth: Int, folder start: String = "") -> ACPWriteCheck {
        guard depth < 3, command.count <= AgentStepDescriber.textLimit else { return .unverifiable }
        let reading = read(command)
        var outcome = ACPWriteCheck.fine
        if reading.opaque { outcome = .unverifiable }
        var folder = start
        var conditional = false
        for simple in reading.commands {
            outcome = merge(outcome, examine(simple, folder: &folder, conditional: &conditional, depth: depth))
        }
        return outcome
    }

    func merge(_ first: ACPWriteCheck, _ second: ACPWriteCheck) -> ACPWriteCheck {
        if first == .protected || second == .protected { return .protected }
        return first == .unverifiable || second == .unverifiable ? .unverifiable : .fine
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func examine(_ simple: Simple, folder: inout String, conditional: inout Bool, depth: Int) -> ACPWriteCheck {
        var outcome = ACPWriteCheck.fine
        // A substitution is a command of its own, wherever it stands: in a word, a redirect, a message, an address.
        for word in simple.words + simple.redirects {
            for inner in word.substitutions { outcome = merge(outcome, check(inner, depth: depth + 1, folder: folder)) }
        }
        for redirect in simple.redirects { outcome = merge(outcome, operand(redirect, folder: folder)) }
        // Variables that move where git works (`GIT_DIR=x git …`, `export GIT_WORK_TREE=x`, `env GIT_DIR=x git …`).
        if simple.words.contains(where: { Self.movesGit($0.text) }) { return .unverifiable }
        var words = simple.words[...]
        while let first = words.first, Self.isAssignment(first.text) { words = words.dropFirst() }
        while let first = words.first, !first.dynamic {
            let name = first.text
            if Self.keywords.contains(name) {
                if Self.conditionals.contains(name) { conditional = true }
                words = words.dropFirst()
            } else if let valued = Self.wrappers[Self.basename(name)] {
                words = words.dropFirst()
                while let next = words.first, Self.isWrapperArgument(next.text) {
                    // `env -C dir cmd` and `sudo -D dir cmd` run the command in another folder.
                    if Self.changesFolder(next.text) { return .unverifiable }
                    words = words.dropFirst()
                    if valued.contains(next.text) { words = words.dropFirst() }
                }
            } else {
                break
            }
        }
        guard let head = words.first else { return outcome }
        if head.dynamic || Self.constructs.contains(head.text) { return .unverifiable }
        if Self.closers.contains(head.text) { return outcome }
        // A program given by a relative path is a script of the agent's.
        if head.text.contains("/"), !head.text.hasPrefix("/") { return .unverifiable }
        let program = Self.basename(head.text)
        let rest = Array(words.dropFirst())
        if program == "cd" || program == "pushd" {
            // A `cd` that may not happen (`a || cd x`, `cd x || …`, in a pipeline, in the background, in a condition or
            // a loop) leaves the folder unknown: the command goes to the user instead of being guessed at.
            let sure: Set<String> = [";", "&&"]
            guard !conditional, sure.contains(simple.before), sure.contains(simple.after) else { return .unverifiable }
            return merge(
                outcome, changeDirectory(rest.filter { !($0.text.hasPrefix("-") && $0.text != "-") }, folder: &folder))
        }
        if program == "popd" { return .unverifiable }
        if Self.opaquePrograms.contains(program) { return .unverifiable }
        if Self.shells.contains(program) {
            // Only a script given on the command line can be read; stdin, `-s`, `-` and a file cannot.
            guard let flag = rest.firstIndex(where: { AgentStepDescriber.isShellFlag($0.text) }),
                flag + 1 < rest.count, !rest[flag + 1].dynamic
            else { return .unverifiable }
            return merge(outcome, check(rest[flag + 1].text, depth: depth + 1, folder: folder))
        }
        if Self.interpreters.contains(program) {
            let harmless: Set<String> = ["--version", "-V", "--help", "-h"]
            return rest.allSatisfy({ harmless.contains($0.text) }) ? outcome : .unverifiable
        }
        if program == "find", rest.contains(where: { Self.findActions.contains($0.text) }) { return .unverifiable }
        if program == "rsync", rest.contains(where: { Self.isRsyncDeletion($0.text) }) { return .unverifiable }
        if program == "git" { return merge(outcome, git(rest, folder: folder)) }
        if Self.textPrograms.contains(program) { return outcome }
        if program == "tar" || program == "unzip" { outcome = merge(outcome, unpacking(program, rest, folder: folder)) }
        let reads = Self.readingPrograms.contains(program)
        let operands = rest.filter { !$0.text.hasPrefix("-") }
        let bulk = Self.bulkPrograms.contains(program)
        // `make -C dir`, `tar -C dir`: what follows is relative to that folder (all the folders met are looked at).
        guard let folders = directoryFolders(program, rest, folder: folder) else { return .unverifiable }
        for word in rest {
            let isDestination =
                Self.destinationLast.contains(program) && operands.count > 1
                && word.text == operands.last?.text
            for place in folders {
                let result =
                    reads && word.glob && !word.expands && word.substitutions.isEmpty
                    ? globs(word, folder: place) : operand(word, folder: place, descend: bulk && !isDestination)
                outcome = merge(outcome, result)
            }
        }
        return outcome
    }

    private func changeDirectory(_ rest: [Word], folder: inout String) -> ACPWriteCheck {
        guard rest.count == 1, !rest[0].dynamic, rest[0].text != "-" else { return .unverifiable }
        let path = rest[0].text.hasPrefix("/") ? rest[0].text : AgentStepDescriber.join(folder, rest[0].text)
        folder = path
        return operand(Word(text: path), folder: "", descend: false)
    }

    // MARK: git

    private func git(_ rest: [Word], folder start: String) -> ACPWriteCheck {
        var outcome = ACPWriteCheck.fine
        // `-C dir` moves where git works, one after another; what follows is relative to the last of them.
        var folder = start
        // Options that run a program may come after the command too (`git fetch --upload-pack=x`).
        if rest.contains(where: { word in Self.gitProgramOptions.contains { word.text.hasPrefix($0) } }) {
            return .unverifiable
        }
        var index = 0
        var subcommand: String?
        while index < rest.count {
            let text = rest[index].text
            if text == "-c" || text.hasPrefix("-c") && text.count > 2 && !text.hasPrefix("--") { return .unverifiable }
            if Self.gitProgramOptions.contains(where: { text.hasPrefix($0) }) { return .unverifiable }
            if text == "-C" {
                guard index + 1 < rest.count, !rest[index + 1].dynamic else { return .unverifiable }
                let target = rest[index + 1].text
                outcome = merge(outcome, operand(rest[index + 1], folder: folder, descend: false))
                folder =
                    target.hasPrefix("/") || target.hasPrefix("~") ? target : AgentStepDescriber.join(folder, target)
                index += 2
                continue
            }
            if text.hasPrefix("-") {
                index += 1
                continue
            }
            subcommand = text
            index += 1
            break
        }
        let arguments = Array(rest[min(index, rest.count)...])
        guard let subcommand else { return outcome }
        let names = arguments.map(\.text)
        if Self.rewritingGit.contains(subcommand) {
            // Only making a branch leaves the files alone.
            let creates =
                (subcommand == "checkout" && (names.contains("-b") || names.contains("-B")))
                || (subcommand == "switch"
                    && (names.contains("-c") || names.contains("-C") || names.contains("--create")))
            // From the current commit only: with another starting point (`git checkout -b x other`) the files of the whole
            // working tree are replaced, the excluded folders too.
            let positional = names.filter { !$0.hasPrefix("-") }
            if !creates || names.contains("--") || positional.count != 1 { return .unverifiable }
            return outcome
        }
        if subcommand == "add" {
            // `git add .` and `-A` would send every file, a protected one too, to the remote.
            let everything = names.contains { ["-A", "--all", "-u", "--update", "."].contains($0) }
            if everything { outcome = merge(outcome, operand(Word(text: "."), folder: folder, descend: true)) }
            for word in arguments where !word.text.hasPrefix("-") {
                outcome = merge(outcome, operand(word, folder: folder, descend: true))
            }
            return outcome
        }
        if Self.plainGit.contains(subcommand) { return outcome }
        // Another command (`git rm`, `git mv`, `git config`): its operands are looked at like those of any program.
        for word in arguments { outcome = merge(outcome, operand(word, folder: folder, descend: true)) }
        return outcome
    }

    /// An archive that is unpacked without `-C` or `-d` goes into the working folder.
    private func unpacking(_ program: String, _ rest: [Word], folder: String) -> ACPWriteCheck {
        let names = rest.map(\.text)
        let extracts: Bool
        let redirected: Bool
        if program == "tar" {
            extracts =
                names.contains {
                    $0 == "--extract" || $0 == "--get" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("x"))
                }
                || (names.first.map { !$0.hasPrefix("-") && $0.contains("x") } ?? false)
            redirected = names.contains { $0 == "-C" || $0.hasPrefix("--directory") }
        } else {
            extracts = true
            redirected = names.contains { $0 == "-d" }
        }
        guard extracts, !redirected else { return .fine }
        return operand(Word(text: "."), folder: folder, descend: true)
    }

    // MARK: Operands

    /// A glob in the operands of a program that only reads: it matters only when it can match a protected place.
    private func globs(_ word: Word, folder: String) -> ACPWriteCheck {
        let pattern = VaultPath.components(AgentStepDescriber.join(folder, word.text)).map(VaultPath.folded)
        guard !pattern.isEmpty else { return .fine }
        for name in visibility.protectedNames {
            let parts = name.split(separator: "/").map(String.init)
            let count = min(pattern.count, parts.count)
            guard count > 0 else { continue }
            if (0..<count).allSatisfy({ fnmatch(pattern[$0], parts[$0], FNM_PERIOD) == 0 }) { return .protected }
        }
        return .fine
    }

    /// One path (a redirect, an operand of a command): protected, outside the vault, or fine.
    func operand(_ word: Word, folder: String, descend: Bool = false) -> ACPWriteCheck {
        let text = word.text
        if Self.isURL(text) { return .fine }
        if word.dynamic { return .unverifiable }
        var outcome = ACPWriteCheck.fine
        for candidate in Self.candidates(of: text) where !Self.isHarmless(candidate) && !Self.isURL(candidate) {
            let path =
                candidate.hasPrefix("/") || candidate.hasPrefix("~")
                ? candidate : AgentStepDescriber.join(folder, candidate)
            switch AgentStepDescriber.target(path: path, folder: false, visibility) {
            case .protected:
                return .protected
            case .outsideVault:
                if !Self.isTemporary(path) { outcome = .unverifiable }
            case .folder(let relative), .file(let relative):
                // A name that does not exist yet (or is not a folder now) is still checked: a file has nothing below it.
                if descend, holdsProtected(relative) { return .protected }
            default:
                break
            }
        }
        return outcome
    }

    /// Whether a folder (or the vault itself) holds a protected place: a command that works on the whole of it would
    /// reach that place without naming it.
    private func holdsProtected(_ relative: String) -> Bool {
        let folded = VaultPath.components(relative).map(VaultPath.folded).joined(separator: "/")
        return visibility.protectedNames.contains { name in
            folded.isEmpty || name == folded || name.hasPrefix(folded + "/")
        }
    }

    private static func isWrapperArgument(_ word: String) -> Bool {
        word.hasPrefix("-") || isAssignment(word) || Double(word) != nil
    }

    /// The variables of git that choose the repository or the working tree.
    private static func movesGit(_ word: String) -> Bool {
        ["GIT_DIR=", "GIT_WORK_TREE=", "GIT_COMMON_DIR=", "GIT_INDEX_FILE=", "GIT_EXEC_PATH=", "GIT_OBJECT_DIRECTORY="]
            .contains { word.hasPrefix($0) }
    }

    /// An option of a wrapper that runs the command in another folder.
    private static func changesFolder(_ word: String) -> Bool {
        word == "-C" || word == "-D" || word.hasPrefix("--chdir") || word.hasPrefix("--directory")
    }

    /// The folders a program works in: where the command stands, and every folder its `-C`/`--directory` options name
    /// one after another (`nil`: one that cannot be told). The operands are looked at in each of them.
    private func directoryFolders(_ program: String, _ rest: [Word], folder: String) -> [String]? {
        guard ["make", "gmake", "tar", "gtar", "bsdtar"].contains(program) else { return [folder] }
        var folders = [folder]
        var current = folder
        var index = 0
        while index < rest.count {
            let text = rest[index].text
            var value: String?
            if text == "-C" || text == "--directory" {
                guard index + 1 < rest.count, !rest[index + 1].dynamic else { return nil }
                value = rest[index + 1].text
                index += 1
            } else if text.hasPrefix("--directory=") {
                value = String(text.dropFirst(12))
            } else if text.hasPrefix("-C"), text.count > 2, program == "make" || program == "gmake" {
                value = String(text.dropFirst(2))
            } else if text.hasPrefix("-"), !text.hasPrefix("--"), text.dropFirst().contains("C"), program != "make" {
                // `-xCf dir a.tar`: the option letters are mixed, the folder cannot be matched to the letter.
                return nil
            }
            if let value {
                if rest[index].dynamic { return nil }
                current = value.hasPrefix("/") || value.hasPrefix("~") ? value : AgentStepDescriber.join(current, value)
                folders.append(current)
            }
            index += 1
        }
        return folders
    }

    private static func isRsyncDeletion(_ word: String) -> Bool {
        word.hasPrefix("--del") || word.hasPrefix("--remove-source")
    }

    private static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals != word.startIndex else { return false }
        return word[..<equals].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func basename(_ word: String) -> String { (word as NSString).lastPathComponent }

    /// `https://…` is an address, not a path (`file://` is one).
    private static func isURL(_ text: String) -> Bool {
        text.contains("://") && !text.lowercased().hasPrefix("file://")
    }

    private static func isHarmless(_ path: String) -> Bool { path.isEmpty || path == "/dev/null" }

    /// The temporary folders, after `..` and `.` are resolved (`/tmp/../Users/x` is not one).
    static func isTemporary(_ path: String) -> Bool {
        // `..` and `.` resolved as text; `/private/tmp` and `/tmp` are the same place.
        func standard(_ text: String) -> String {
            let resolved = URL(fileURLWithPath: text).standardized.path
            return resolved.hasPrefix("/private/") ? String(resolved.dropFirst(8)) : resolved
        }
        let given = standard(path)
        let roots = ["/tmp", "/private/tmp", "/var/folders", "/private/var/folders", NSTemporaryDirectory()].map(
            standard)
        return roots.contains { given == $0 || given.hasPrefix($0 + "/") }
    }

    /// The word itself and what follows an option letter, `=`, `@`, `:` or `,` (`-ofile`, `--output=file`, `@file`).
    private static func candidates(of word: String) -> [String] {
        var result: [String] = []
        var plain = Substring(word)
        while plain.hasPrefix("-") { plain = plain.dropFirst() }
        result.append(String(plain))
        if word.hasPrefix("-"), !word.hasPrefix("--"), word.count > 2 { result.append(String(word.dropFirst(2))) }
        for piece in plain.split(whereSeparator: { "=@:,".contains($0) }) where piece.count < plain.count {
            result.append(String(piece))
        }
        return result
    }
}
