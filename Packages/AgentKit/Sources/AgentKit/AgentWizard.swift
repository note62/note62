import Foundation
import VaultKit

/// The answers of the wizard of `AGENTS.md` (#824, part B) and the block of the file it writes. The block sits
/// between two HTML comments, so the wizard can find it later, read the answers back from the marker and replace
/// just that part; everything else in the file stays as the owner wrote it.
public struct AgentWizardAnswers: Sendable, Equatable, Codable {
    public enum SelfReference: String, Sendable, Codable, CaseIterable {
        case feminine, masculine, neutral
    }

    public enum Tone: String, Sendable, Codable, CaseIterable {
        case concise, friendly, formal
    }

    public enum Address: String, Sendable, Codable, CaseIterable {
        case informal, formal
    }

    public enum ReplyLanguage: String, Sendable, Codable, CaseIterable {
        /// The language of the app (`TextLanguage` the block is written in).
        case app
        /// The language the person writes in.
        case user
    }

    /// How the agent is called; empty means no name.
    public var name: String
    public var selfReference: SelfReference
    public var tone: Tone
    public var address: Address
    public var replyLanguage: ReplyLanguage
    public var confirmDestructive: Bool
    public var changeOnlyWhenAsked: Bool
    /// Folders (paths in the vault) the agent must not touch.
    public var protectedFolders: [String]
    public var useNote62Tools: Bool

    public init(
        name: String = "", selfReference: SelfReference = .neutral, tone: Tone = .concise,
        address: Address = .informal, replyLanguage: ReplyLanguage = .app, confirmDestructive: Bool = true,
        changeOnlyWhenAsked: Bool = true, protectedFolders: [String] = [], useNote62Tools: Bool = true
    ) {
        self.name = name
        self.selfReference = selfReference
        self.tone = tone
        self.address = address
        self.replyLanguage = replyLanguage
        self.confirmDestructive = confirmDestructive
        self.changeOnlyWhenAsked = changeOnlyWhenAsked
        self.protectedFolders = protectedFolders
        self.useNote62Tools = useNote62Tools
    }
}

public enum AgentWizard {
    public static let startMarker = "<!-- note62:wizard:start -->"
    public static let endMarker = "<!-- note62:wizard:end -->"
    static let answersPrefix = "<!-- note62:wizard:answers "
    static let answersSuffix = " -->"

    /// What ``write(in:answers:language:folders:allowAppend:)`` did.
    public enum Outcome: Sendable, Equatable {
        /// A new `AGENTS.md` was written (the wizard block and the conventions of Note62).
        case created
        /// The block of the wizard in the existing file was replaced; the rest is untouched.
        case updated
        /// The file has no block of the wizard. Nothing was written: the block would be added at the end of the
        /// file, which needs a confirmation (call again with `allowAppend`).
        case needsConfirmation
        /// The file is locked, or its markers are damaged, or it changed meanwhile: left as it is.
        case untouched
    }

    // MARK: Block

    /// The block with markers and the answers in the first comment, without a line ending at the end.
    public static func block(
        answers: AgentWizardAnswers, language: TextLanguage, lineEnding: String = "\n"
    ) -> String {
        var lines = [startMarker, answersComment(answers), ""]
        lines += body(answers, language)
        lines.append(endMarker)
        return lines.joined(separator: lineEnding)
    }

    private static func answersComment(_ answers: AgentWizardAnswers) -> String {
        // Base64 keeps `--` and `>` of the person's text from closing the comment.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(answers)) ?? Data()
        return answersPrefix + data.base64EncodedString() + answersSuffix
    }

    private static func body(_ a: AgentWizardAnswers, _ language: TextLanguage) -> [String] {
        let name = a.name.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).joined(separator: " ")
        var lines: [String] = [
            language.text(
                en: "## Personality and rules (Note62 wizard)", cs: "## Osobnost a pravidla (průvodce Note62)",
                de: "## Persönlichkeit und Regeln (Note62-Assistent)",
                es: "## Personalidad y reglas (asistente de configuración de Note62)",
                fr: "## Personnalité et règles (assistant de configuration de Note62)"
            ), "",
        ]
        if !name.isEmpty {
            lines.append(
                language.text(
                    en: "- Your name is \u{201C}\(name)\u{201D}.", cs: "- Jmenuješ se „\(name)“.",
                    de: "- Du heißt „\(name)“.", es: "- Te llamas “\(name)”.",
                    fr: "- Tu t’appelles «\u{00A0}\(name)\u{00A0}»."))
        }
        lines += styleLines(a, language)
        lines += cautionLines(a, language)
        lines.append("")
        lines.append(
            language.text(
                en: "_These are instructions to the agent, not a technical lock. An agent can break them._",
                cs: "_Tyto pokyny jsou prosba k agentovi, ne technický zámek. Agent je může porušit._",
                de:
                    "_Das sind Anweisungen an den Agenten, keine technische Sperre. Ein Agent kann gegen sie verstoßen._",
                es: "_Son instrucciones para el agente, no un bloqueo técnico. Un agente puede incumplirlas._",
                fr: "_Ce sont des instructions pour l’agent, pas un verrou technique. Un agent peut les enfreindre._"))
        return lines
    }

    /// How the agent speaks: gender, tone, address and language.
    private static func styleLines(_ a: AgentWizardAnswers, _ language: TextLanguage) -> [String] {
        [
            selfReferenceLine(a.selfReference, language), toneLine(a.tone, language), addressLine(a.address, language),
            replyLanguageLine(a.replyLanguage, language),
        ]
    }

    private static func selfReferenceLine(
        _ value: AgentWizardAnswers.SelfReference, _ language: TextLanguage
    ) -> String {
        switch value {
        case .feminine:
            language.text(
                en: "- Refer to yourself in the feminine.", cs: "- O sobě mluv v ženském rodě.",
                de: "- Sprich von dir in der weiblichen Form.", es: "- Habla de ti en femenino.",
                fr: "- Parle de toi au féminin.")
        case .masculine:
            language.text(
                en: "- Refer to yourself in the masculine.", cs: "- O sobě mluv v mužském rodě.",
                de: "- Sprich von dir in der männlichen Form.", es: "- Habla de ti en masculino.",
                fr: "- Parle de toi au masculin.")
        case .neutral:
            language.text(
                en: "- Refer to yourself in a gender-neutral way.",
                cs: "- O sobě mluv neutrálně, bez rodu (např. „Mám hotovo“ místo „Jsem hotový“).",
                de: "- Sprich von dir geschlechtsneutral.", es: "- Habla de ti de forma neutra, sin marcar el género.",
                fr: "- Parle de toi de façon neutre, sans marquer le genre.")
        }
    }

    private static func toneLine(_ value: AgentWizardAnswers.Tone, _ language: TextLanguage) -> String {
        switch value {
        case .concise:
            language.text(
                en: "- Answer briefly and to the point.", cs: "- Odpovídej stručně a věcně.",
                de: "- Antworte kurz und sachlich.", es: "- Responde de forma breve y concreta.",
                fr: "- Réponds de façon brève et précise.")
        case .friendly:
            language.text(
                en: "- Answer in a friendly, relaxed tone.", cs: "- Odpovídej přátelsky a uvolněně.",
                de: "- Antworte freundlich und locker.", es: "- Responde en un tono cercano y relajado.",
                fr: "- Réponds sur un ton amical et détendu.")
        case .formal:
            language.text(
                en: "- Answer in a formal, polite tone.", cs: "- Odpovídej formálně a uctivě.",
                de: "- Antworte förmlich und höflich.", es: "- Responde en un tono formal y cortés.",
                fr: "- Réponds sur un ton formel et poli.")
        }
    }

    private static func addressLine(_ value: AgentWizardAnswers.Address, _ language: TextLanguage) -> String {
        switch value {
        case .informal:
            language.text(
                en: "- Address me informally.", cs: "- Mně tykej.", de: "- Duze mich.", es: "- Trátame de tú.",
                fr: "- Tutoie-moi.")
        case .formal:
            language.text(
                en: "- Address me formally.", cs: "- Mně vykej.", de: "- Sieze mich.", es: "- Trátame de usted.",
                fr: "- Vouvoie-moi.")
        }
    }

    private static func replyLanguageLine(
        _ value: AgentWizardAnswers.ReplyLanguage, _ language: TextLanguage
    ) -> String {
        switch value {
        case .app:
            language.text(
                en: "- Answer in English.", cs: "- Odpovídej česky.", de: "- Antworte auf Deutsch.",
                es: "- Responde en español.", fr: "- Réponds en français.")
        case .user:
            language.text(
                en: "- Answer in the language I write in.", cs: "- Odpovídej jazykem, kterým píšu.",
                de: "- Antworte in der Sprache, in der ich schreibe.", es: "- Responde en el idioma en el que escribo.",
                fr: "- Réponds dans la langue dans laquelle j’écris.")
        }
    }

    /// What the agent must ask for or leave alone.
    private static func cautionLines(_ a: AgentWizardAnswers, _ language: TextLanguage) -> [String] {
        var lines: [String] = []
        if a.confirmDestructive {
            lines.append(
                language.text(
                    en: "- Delete or move notes only after I confirm.",
                    cs: "- Poznámky mazej a přesouvej jen po mém potvrzení.",
                    de: "- Lösche oder verschiebe Notizen erst, wenn ich es bestätigt habe.",
                    es: "- Elimina o mueve notas solo después de que yo lo confirme.",
                    fr: "- Ne supprime et ne déplace des notes qu’après ma confirmation."))
        }
        if a.changeOnlyWhenAsked {
            lines.append(
                language.text(
                    en: "- Do not change notes unless I ask you to.", cs: "- Poznámky neměň, dokud o to nepožádám.",
                    de: "- Ändere Notizen nur, wenn ich dich darum bitte.",
                    es: "- No modifiques notas si no te lo pido.",
                    fr: "- Ne modifie pas les notes, sauf si je te le demande."))
        }
        if a.useNote62Tools {
            lines.append(
                language.text(
                    en: "- Work with notes through the Note62 tools (MCP), not by editing the files on disk.",
                    cs: "- S poznámkami pracuj přes nástroje Note62 (MCP), ne přímo přes soubory na disku.",
                    de:
                        "- Arbeite mit Notizen über die Werkzeuge von Note62 (MCP), nicht durch direktes Bearbeiten der Dateien.",
                    es:
                        "- Trabaja con las notas mediante las herramientas de Note62 (MCP), no editando los archivos del disco.",
                    fr:
                        "- Travaille sur les notes avec les outils de Note62 (MCP), pas en modifiant les fichiers sur le disque."
                ))
        }
        let folders = a.protectedFolders.filter { !$0.isEmpty }
        if !folders.isEmpty {
            lines.append(
                language.text(
                    en: "- Do not touch these folders (do not read or write them):",
                    cs: "- Do těchto složek nesahej (nečti je a nepiš do nich):",
                    de: "- Rühre diese Ordner nicht an (weder lesen noch schreiben):",
                    es: "- No toques estas carpetas (no las leas ni escribas en ellas):",
                    fr: "- Ne touche pas à ces dossiers (ni lecture, ni écriture)\u{00A0}:"))
            lines += folders.map { "  - " + ExcludedFoldersBlock.codeSpan($0) }
        }
        return lines
    }

    // MARK: Reading back

    /// The answers stored in the marker of `text`, or `nil` when there is no block or the marker is unreadable.
    public static func answers(in text: String) -> AgentWizardAnswers? {
        guard case .found(let range) = markerRange(in: text) else { return nil }
        let blockText = text[range]
        guard let open = blockText.range(of: answersPrefix),
            let close = blockText.range(of: answersSuffix, range: open.upperBound..<blockText.endIndex),
            let data = Data(base64Encoded: String(blockText[open.upperBound..<close.lowerBound]))
        else { return nil }
        return try? JSONDecoder().decode(AgentWizardAnswers.self, from: data)
    }

    private enum Markers {
        case none
        case found(Range<String.Index>)
        case damaged
    }

    private static func markerRange(in text: String) -> Markers {
        let starts = text.ranges(of: startMarker)
        let ends = text.ranges(of: endMarker)
        if starts.isEmpty && ends.isEmpty { return .none }
        // Exactly one start followed by exactly one end; anything else could swallow text of the owner.
        guard starts.count == 1, ends.count == 1, let start = starts.first, let end = ends.first,
            start.upperBound <= end.lowerBound
        else { return .damaged }
        return .found(start.lowerBound..<end.upperBound)
    }

    // MARK: Merging

    /// The text with the block of the wizard replaced; `nil` when there is no (or a damaged) block.
    public static func replacingBlock(
        in text: String, answers: AgentWizardAnswers, language: TextLanguage
    ) -> String? {
        guard case .found(let range) = markerRange(in: text) else { return nil }
        let eol = text.contains("\r\n") ? "\r\n" : "\n"
        return text.replacingCharacters(in: range, with: block(answers: answers, language: language, lineEnding: eol))
    }

    /// The text with the block added at the end after a blank line (the rest stays as it is).
    public static func appendingBlock(
        to text: String, answers: AgentWizardAnswers, language: TextLanguage
    ) -> String {
        let eol = text.contains("\r\n") ? "\r\n" : "\n"
        let separator = text.isEmpty ? "" : (text.hasSuffix(eol) ? eol : eol + eol)
        return text + separator + block(answers: answers, language: language, lineEnding: eol) + eol
    }

    /// The text of a new `AGENTS.md`: the block of the wizard, then the conventions of Note62.
    public static func newFile(
        answers: AgentWizardAnswers, language: TextLanguage, folders: AgentInstructionsFile.Folders,
        structure: AgentVaultStructure.Layout = AgentVaultStructure.Layout()
    ) -> String {
        // The wizard block says whether the agent changes notes unasked, so the template must not say it too.
        let template = AgentInstructionsFile.template(folders: folders).replacingOccurrences(
            of: "- Change only what you were asked to change. Keep the rest of a note exactly as it is.",
            with: "- Keep the rest of a note exactly as it is when you edit it.")
        let structureBlock =
            structure.hasRoles ? AgentVaultStructure.block(layout: structure, language: language) + "\n\n" : ""
        return block(answers: answers, language: language) + "\n\n" + structureBlock + template
    }

    // MARK: Vault

    /// The answers the wizard shows: the stored ones from the block of `AGENTS.md`, else the defaults.
    public static func currentAnswers(in vault: Vault) -> (answers: AgentWizardAnswers?, hasFile: Bool) {
        guard let text = try? vault.readNote(at: AgentInstructionsFile.agentsName) else { return (nil, false) }
        return (answers(in: text), true)
    }

    /// Writes the result of the wizard. A new file gets the block and the conventions; an existing file keeps all it
    /// has: only the block of the wizard is replaced, and a file without the block is not changed until
    /// `allowAppend` (the person confirmed): then the block is added at its end.
    @discardableResult
    public static func write(
        in vault: Vault, answers: AgentWizardAnswers, language: TextLanguage,
        folders: AgentInstructionsFile.Folders, structure: AgentVaultStructure.Layout = AgentVaultStructure.Layout(),
        allowAppend: Bool
    ) throws -> Outcome {
        let name = AgentInstructionsFile.agentsName
        if let lock = try? vault.url(for: name + ".n62lock"), FileManager.default.fileExists(atPath: lock.path) {
            return .untouched
        }
        let existing: String
        do {
            existing = try vault.readNote(at: name)
        } catch VaultError.notFound {
            do {
                try vault.createFile(
                    Data(
                        newFile(answers: answers, language: language, folders: folders, structure: structure).utf8),
                    at: name)
                return .created
            } catch VaultError.alreadyExists {
                return .untouched
            }
        }
        if existing.drop(while: { $0 == "\u{FEFF}" }).hasPrefix("N62LOCK ") { return .untouched }
        if case .damaged = markerRange(in: existing) { return .untouched }
        if case .damaged = AgentVaultStructure.markerRange(in: existing) { return .untouched }
        var text = existing
        // Adding a block to text of the owner needs a confirmation; replacing a block of ours does not.
        var adds = false
        if let replaced = replacingBlock(in: text, answers: answers, language: language) {
            text = replaced
        } else if isOnlyExcludedBlock(existing) {
            // The file Note62 made for the excluded folders (nothing else in it): the rules go before the block.
            let eol = existing.contains("\r\n") ? "\r\n" : "\n"
            let text = newFile(answers: answers, language: language, folders: folders, structure: structure)
                .replacingOccurrences(of: "\n", with: eol)
            return try save(text + eol + existing, over: existing, in: vault, success: .created)
        } else {
            adds = true
            text = appendingBlock(to: text, answers: answers, language: language)
        }
        // The structure block follows the roles of the folders, in the language of the wizard block.
        if let replaced = AgentVaultStructure.replacingBlock(in: text, layout: structure, language: language) {
            text = replaced
        } else if structure.hasRoles {
            adds = true
            text = AgentVaultStructure.appendingBlock(to: text, layout: structure, language: language)
        }
        if adds && !allowAppend { return .needsConfirmation }
        return try save(text, over: existing, in: vault, success: .updated)
    }

    /// The file Note62 made for the excluded folders: nothing else in it.
    private static func isOnlyExcludedBlock(_ text: String) -> Bool {
        guard let withoutBlock = ExcludedFoldersBlock.updated(text, folders: []) else { return false }
        return withoutBlock.allSatisfy(\.isWhitespace) && !text.allSatisfy(\.isWhitespace)
    }

    private static func save(
        _ text: String, over existing: String, in vault: Vault, success: Outcome
    ) throws -> Outcome {
        do {
            try vault.writeNote(text, to: AgentInstructionsFile.agentsName, ifUnchangedFrom: existing)
            return success
        } catch VaultError.conflict {
            return .untouched
        }
    }
}
