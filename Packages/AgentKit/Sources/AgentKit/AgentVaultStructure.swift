import Foundation
import VaultKit

/// The block "Vault structure (Note62)" of `AGENTS.md` (#901): the folders of the vault by their roles (docs/01),
/// what belongs in them and what an agent may do there, where a new task goes, how a project is made and what a
/// review covers. Like the block of the wizard it sits between two HTML comments, so Note62 can replace just that
/// part when the roles change; the text of the owner outside of it is never touched. The text says nothing about
/// the content of a vault: only roles and the folders that have them.
public enum AgentVaultStructure {
    public static let startMarker = "<!-- note62:structure:start -->"
    public static let endMarker = "<!-- note62:structure:end -->"

    /// The folders by role (vault paths); a role without a folder (or not used) is `nil` and is left out.
    public struct Layout: Sendable, Equatable {
        public var inbox: String?
        public var projects: String?
        public var areas: String?
        public var resources: String?
        public var archive: String?
        public var journal: String?
        /// Not a role: the folder of the templates from the settings of the vault.
        public var templates: String

        public init(
            inbox: String? = nil, projects: String? = nil, areas: String? = nil, resources: String? = nil,
            archive: String? = nil, journal: String? = nil, templates: String = VaultSettings.defaultTemplatesFolder
        ) {
            self.inbox = inbox
            self.projects = projects
            self.areas = areas
            self.resources = resources
            self.archive = archive
            self.journal = journal
            self.templates = templates
        }

        /// The roles of `vault` that have an existing folder.
        public init(vault: Vault) {
            self.init(
                inbox: vault.folder(for: .inbox), projects: vault.folder(for: .projects),
                areas: vault.folder(for: .areas), resources: vault.folder(for: .resources),
                archive: vault.folder(for: .archive),
                journal: vault.folderRoles.isUnused(.journal) ? nil : vault.folder(for: .journal),
                templates: TemplatesFolder(VaultSettings.load(from: vault).templatesFolder, in: vault).path)
        }

        /// True when some role has a folder; without one there is no block (the templates alone are no structure).
        public var hasRoles: Bool {
            [inbox, projects, areas, resources, archive, journal].contains { $0 != nil }
        }
    }

    // MARK: Text

    /// The block with markers, without a line ending at the end. Empty layout gives just the markers' text of
    /// the roles that exist; callers do not write a block when ``Layout/hasRoles`` is false.
    public static func block(layout: Layout, language: AgentWizardLanguage, lineEnding: String = "\n") -> String {
        let cs = language == .czech
        var lines = [startMarker, cs ? "## Struktura vaultu (Note62)" : "## Vault structure (Note62)", ""]
        lines.append(
            cs
                ? "Složky podle rolí z nastavení vaultu. Tento blok spravuje Note62 a při změně rolí ho přepíše."
                : "The folders by the roles set in the vault settings. Note62 maintains this block and rewrites it when the roles change."
        )
        lines.append("")
        lines += table(layout, cs)
        lines += taskLines(layout, cs)
        lines += projectLines(layout, cs)
        lines += reviewLines(layout, cs)
        lines.append(endMarker)
        return lines.joined(separator: lineEnding)
    }

    private static func folderCell(_ path: String) -> String {
        ExcludedFoldersBlock.codeSpan(path + "/").replacingOccurrences(of: "|", with: "\\|")
    }

    private static func table(_ layout: Layout, _ cs: Bool) -> [String] {
        var lines = [
            cs
                ? "| Složka | Role | Co do ní patří | Co v ní smíš |"
                : "| Folder | Role | What belongs there | What you may do |",
            "|---|---|---|---|",
        ]
        func row(_ path: String?, _ role: String, _ what: String, _ may: String) {
            if let path { lines.append("| \(folderCell(path)) | \(role) | \(what) | \(may) |") }
        }
        row(
            layout.inbox, "Inbox", cs ? "nezpracované věci" : "unprocessed things",
            cs
                ? "zapisovat, když nevíš kam; nic odtud nemazat"
                : "write here when you do not know where; delete nothing")
        row(
            layout.projects, cs ? "Projekty" : "Projects",
            cs
                ? "jedna poznámka (nebo složka) na projekt s cílem a termínem"
                : "one note (or folder) per project with a goal and a deadline",
            cs ? "zakládat a měnit jen na pokyn" : "create and change only when asked")
        row(
            layout.areas, cs ? "Oblasti" : "Areas",
            cs ? "dlouhodobé oblasti, v každé rozcestník oblasti" : "long-term areas, each with an index note",
            cs ? "číst, doplňovat rozcestník na pokyn" : "read; extend the index note when asked")
        row(
            layout.resources, cs ? "Zdroje" : "Resources", cs ? "referenční materiál" : "reference material",
            cs ? "jen číst" : "read only")
        row(
            layout.archive, cs ? "Archiv" : "Archive",
            cs ? "dokončené projekty a neaktivní věci" : "finished projects and inactive things",
            cs ? "přesouvat sem jen na pokyn nebo po potvrzení" : "move things here only when asked or after I confirm")
        row(
            layout.journal, cs ? "Denní poznámky" : "Daily notes",
            cs
                ? "denní poznámky, pojmenované podle formátu z nastavení"
                : "daily notes, named by the format in the settings",
            cs ? "psát do dnešní poznámky, když o to požádám" : "write to today's note when I ask")
        if layout.hasRoles {
            row(
                layout.templates, cs ? "Šablony" : "Templates", cs ? "šablony poznámek" : "note templates",
                cs ? "jen číst" : "read only")
        }
        return lines + [""]
    }

    private static func taskLines(_ layout: Layout, _ cs: Bool) -> [String] {
        var lines = [cs ? "### Kam zapsat nový úkol" : "### Where to put a new task", ""]
        var steps = [cs ? "poznámka, ke které úkol patří" : "the note the task belongs to"]
        switch (layout.projects, layout.areas) {
        case (let proj?, let area?):
            steps.append(
                cs
                    ? "poznámka projektu (\(folderCell(proj))) nebo rozcestník oblasti (\(folderCell(area)))"
                    : "the note of the project (\(folderCell(proj))) or the index note of the area (\(folderCell(area)))"
            )
        case (let proj?, nil):
            steps.append(
                cs ? "poznámka projektu (\(folderCell(proj)))" : "the note of the project (\(folderCell(proj)))")
        case (nil, let area?):
            steps.append(
                cs ? "rozcestník oblasti (\(folderCell(area)))" : "the index note of the area (\(folderCell(area)))")
        case (nil, nil): break
        }
        if let inbox = layout.inbox {
            steps.append(cs ? "Inbox (\(folderCell(inbox)))" : "the inbox (\(folderCell(inbox)))")
        }
        lines += steps.enumerated().map { "\($0.offset + 1). \($0.element)" }
        lines.append("")
        lines.append(
            cs
                ? "Úkol zapiš ve formátu ze sekce „Tasks“ tohoto souboru (nástroj `add_task` drží řádek platný). "
                    + "Nevíš-li, kam patří, zeptej se."
                : "Write the task in the format of the section \u{201C}Tasks\u{201D} of this file "
                    + "(the tool `add_task` keeps the line valid). "
                    + "If you cannot tell where it belongs, ask."
        )
        return lines + [""]
    }

    private static func projectLines(_ layout: Layout, _ cs: Bool) -> [String] {
        guard let projects = layout.projects else { return [] }
        var lines = [cs ? "### Projekt" : "### Projects", ""]
        let area = layout.areas != nil
        let keys =
            area
            ? "`type: project`, `status: active`, `area: <\(cs ? "oblast" : "area")>`"
            : "`type: project`, `status: active`"
        lines.append(
            cs
                ? "- Projekt je poznámka \(ExcludedFoldersBlock.codeSpan(projects + "/Název projektu.md")) "
                    + "(větší projekt může mít složku se stejnou poznámkou uvnitř). "
                    + "Název je krátký a výstižný; cíl a termín patří na začátek textu."
                : "- A project is a note \(ExcludedFoldersBlock.codeSpan(projects + "/Project name.md")) "
                    + "(a bigger project may have a folder with a note of the same name inside). "
                    + "The name is short and clear; the goal and the deadline go at the top of the text."
        )
        lines.append(
            cs
                ? "- Frontmatter: \(keys); po dokončení `status: done`."
                : "- Frontmatter: \(keys); `status: done` when finished.")
        if let archive = layout.archive {
            lines.append(
                cs
                    ? "- Dokončený nebo opuštěný projekt přesuň do \(folderCell(archive)), ale až po mém potvrzení."
                    : "- Move a finished or abandoned project to \(folderCell(archive)), but only after I confirm.")
        }
        return lines + [""]
    }

    private static func reviewLines(_ layout: Layout, _ cs: Bool) -> [String] {
        var items: [String] = []
        if let inbox = layout.inbox {
            items.append(cs ? "nezpracované věci v \(folderCell(inbox))" : "unprocessed things in \(folderCell(inbox))")
        }
        if layout.projects != nil {
            items.append(cs ? "rozpracované projekty (`status: active`)" : "projects in progress (`status: active`)")
        }
        items.append(cs ? "úkoly po termínu" : "tasks past their due date")
        var lines = [cs ? "### Revize" : "### Review", ""]
        lines.append(
            cs
                ? "Když tě požádám o revizi, projdi: " + items.joined(separator: "; ") + "."
                : "When I ask for a review, go through: " + items.joined(separator: "; ") + ".")
        lines.append(
            cs
                ? "Nic přitom nemaž ani nepřesouvej bez mého potvrzení; navrhni, co a kam."
                : "Delete or move nothing without my confirmation; propose what and where.")
        return lines
    }

    // MARK: Markers and merging

    enum Markers {
        case none
        case found(Range<String.Index>)
        case damaged
    }

    static func markerRange(in text: String) -> Markers {
        let starts = text.ranges(of: startMarker)
        let ends = text.ranges(of: endMarker)
        if starts.isEmpty && ends.isEmpty { return .none }
        // Exactly one start followed by exactly one end; anything else could swallow text of the owner.
        guard starts.count == 1, ends.count == 1, let start = starts.first, let end = ends.first,
            start.upperBound <= end.lowerBound
        else { return .damaged }
        return .found(start.lowerBound..<end.upperBound)
    }

    /// The language the block in `text` is written in, or `nil` when there is none.
    public static func language(in text: String) -> AgentWizardLanguage? {
        guard case .found(let range) = markerRange(in: text) else { return nil }
        return text[range].contains("## Struktura vaultu") ? .czech : .english
    }

    /// The text with the block replaced by the one of `layout`, or removed when `layout` has no roles; `nil` when
    /// there is no (or a damaged) block.
    static func replacingBlock(in text: String, layout: Layout, language: AgentWizardLanguage) -> String? {
        guard case .found(let range) = markerRange(in: text) else { return nil }
        let eol = text.contains("\r\n") ? "\r\n" : "\n"
        if layout.hasRoles {
            return text.replacingCharacters(in: range, with: block(layout: layout, language: language, lineEnding: eol))
        }
        var before = String(text[..<range.lowerBound])
        var after = String(text[range.upperBound...])
        if after.hasPrefix(eol) { after.removeFirst(eol.count) }
        if after.isEmpty, before.hasSuffix(eol + eol) { before.removeLast(eol.count) }
        return before + after
    }

    /// The text with the block added at the end after a blank line (the rest stays as it is).
    static func appendingBlock(to text: String, layout: Layout, language: AgentWizardLanguage) -> String {
        let eol = text.contains("\r\n") ? "\r\n" : "\n"
        let separator = text.isEmpty ? "" : (text.hasSuffix(eol) ? eol : eol + eol)
        return text + separator + block(layout: layout, language: language, lineEnding: eol) + eol
    }

    // MARK: Refreshing after a change of roles

    /// How the block in `AGENTS.md` stands against the roles of the vault.
    public enum Status: Sendable, Equatable {
        /// There is no file, it is locked or damaged, or it has no block: nothing to offer.
        case absent
        /// The block is what the roles would give now.
        case current
        /// The roles changed since the block was written.
        case outdated
    }

    private static func existingText(in vault: Vault) -> String? {
        let name = AgentInstructionsFile.agentsName
        if let lock = try? vault.url(for: name + ".n62lock"), FileManager.default.fileExists(atPath: lock.path) {
            return nil
        }
        guard let text = try? vault.readNote(at: name), !text.drop(while: { $0 == "\u{FEFF}" }).hasPrefix("N62LOCK ")
        else { return nil }
        return text
    }

    /// Compares the block of `AGENTS.md` with the roles of the vault. Reads only; the offer to refresh is the
    /// caller's, nothing is written on its own.
    public static func status(in vault: Vault) -> Status {
        guard let text = existingText(in: vault), let language = language(in: text),
            let replaced = replacingBlock(in: text, layout: Layout(vault: vault), language: language)
        else { return .absent }
        return replaced == text ? .current : .outdated
    }

    /// Replaces (or, with no roles left, removes) the block in `AGENTS.md`, in the language it was written in. The
    /// file is written only while it is what was read; returns whether it was changed.
    @discardableResult
    public static func refresh(in vault: Vault) throws -> Bool {
        guard let text = existingText(in: vault), let language = language(in: text),
            let replaced = replacingBlock(in: text, layout: Layout(vault: vault), language: language),
            replaced != text
        else { return false }
        do {
            try vault.writeNote(replaced, to: AgentInstructionsFile.agentsName, ifUnchangedFrom: text)
            return true
        } catch VaultError.conflict {
            return false
        }
    }
}
