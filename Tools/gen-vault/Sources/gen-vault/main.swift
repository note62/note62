import Foundation
import GenVaultCore

let usage = """
    Usage: gen-vault [--count N] [--seed S] <target folder>

      --count N   number of notes (default 10000)
      --seed S    generator seed (default 1); the same seed and count give the same tree
      --force     allow writing into a folder that is not empty (existing files are overwritten)
      --help      this help

    The target folder must be new or empty. The hash of the tree (FNV-1a 64) is printed at the end.
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("gen-vault: \(message)\n".utf8))
    exit(2)
}

var count = 10_000
var seed: UInt64 = 1
var force = false
var target: String?

var args = CommandLine.arguments.dropFirst()
while let arg = args.popFirst() {
    switch arg {
    case "--help", "-h":
        print(usage)
        exit(0)
    case "--count":
        guard let value = args.popFirst(), let n = Int(value), n >= 0 else {
            fail("--count expects a non-negative number")
        }
        count = n
    case "--seed":
        guard let value = args.popFirst(), let n = UInt64(value) else { fail("--seed expects a non-negative number") }
        seed = n
    case "--force":
        force = true
    default:
        if arg.hasPrefix("--") { fail("unknown option \(arg)") }
        guard target == nil else { fail("the target folder is given twice") }
        target = arg
    }
}

guard let target else { fail("the target folder is missing\n\n\(usage)") }
let root = URL(fileURLWithPath: target, isDirectory: true)
let fm = FileManager.default

if let existing = try? fm.contentsOfDirectory(atPath: root.path), !existing.isEmpty, !force {
    fail("the target folder \(target) is not empty (use --force)")
}

let clock = ContinuousClock()
let start = clock.now
do {
    var createdDirectories = Set<String>()
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let result = try VaultGenerator.generate(count: count, seed: seed) { path, data in
        let file = root.appendingPathComponent(path)
        let directory = file.deletingLastPathComponent()
        if createdDirectories.insert(directory.path).inserted {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try data.write(to: file)
    }
    let elapsed = clock.now - start
    print("notes: \(result.noteCount), attachments: \(result.attachmentCount), tasks: \(result.taskCount)")
    print(
        "links: \(result.linkCount) (unresolved notes: \(result.unresolvedLinkCount), "
            + "unresolved headings and blocks: \(result.unresolvedFragmentCount))"
    )
    print("tree hash: \(result.treeHashString)")
    print("time: \(elapsed)")
} catch {
    fail("writing failed: \(error)")
}
