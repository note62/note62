import Foundation
import GenVaultCore

let usage = """
    Použití: gen-vault [--count N] [--seed S] <cílová složka>

      --count N   počet poznámek (výchozí 10000)
      --seed S    seed generátoru (výchozí 1); stejný seed a count dají stejný strom
      --force     povolí zápis do neprázdné složky (existující soubory se přepíšou)
      --help      tato nápověda

    Cílová složka musí být nová nebo prázdná. Na konci se vypíše hash stromu (FNV-1a 64).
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
        guard let value = args.popFirst(), let n = Int(value), n >= 0 else { fail("--count očekává nezáporné číslo") }
        count = n
    case "--seed":
        guard let value = args.popFirst(), let n = UInt64(value) else { fail("--seed očekává nezáporné číslo") }
        seed = n
    case "--force":
        force = true
    default:
        if arg.hasPrefix("--") { fail("neznámý přepínač \(arg)") }
        guard target == nil else { fail("cíl je zadaný dvakrát") }
        target = arg
    }
}

guard let target else { fail("chybí cílová složka\n\n\(usage)") }
let root = URL(fileURLWithPath: target, isDirectory: true)
let fm = FileManager.default

if let existing = try? fm.contentsOfDirectory(atPath: root.path), !existing.isEmpty, !force {
    fail("cílová složka \(target) není prázdná (použijte --force)")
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
    print("poznámek: \(result.noteCount), příloh: \(result.attachmentCount), úkolů: \(result.taskCount)")
    print(
        "odkazů: \(result.linkCount) (nevyřešených poznámek: \(result.unresolvedLinkCount), "
            + "nevyřešených nadpisů a bloků: \(result.unresolvedFragmentCount))"
    )
    print("hash stromu: \(result.treeHashString)")
    print("čas: \(elapsed)")
} catch {
    fail("zápis selhal: \(error)")
}
