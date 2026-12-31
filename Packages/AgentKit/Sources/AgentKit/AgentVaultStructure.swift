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
    public static func block(layout: Layout, language: TextLanguage, lineEnding: String = "\n") -> String {
        var lines = [startMarker, heading(language) + " (Note62)", ""]
        lines.append(
            language.text(
                en: "The folders by the roles set in the vault settings. "
                    + "Note62 maintains this block and rewrites it when the roles change.",
                cs: "Složky podle rolí z nastavení vaultu. Tento blok spravuje Note62 a při změně rolí ho přepíše.",
                de: "Die Ordner nach den Rollen aus den Einstellungen des Vaults. "
                    + "Note62 pflegt diesen Block und schreibt ihn neu, wenn sich die Rollen ändern.",
                es: "Las carpetas según las funciones definidas en los ajustes de la bóveda. "
                    + "Note62 mantiene este bloque y lo reescribe cuando cambian las funciones.",
                fr: "Les dossiers selon les rôles définis dans les réglages du coffre. "
                    + "Note62 gère ce bloc et le réécrit quand les rôles changent.")
        )
        lines.append("")
        lines += table(layout, language)
        lines += taskLines(layout, language)
        lines += projectLines(layout, language)
        lines += reviewLines(layout, language)
        lines.append(endMarker)
        return lines.joined(separator: lineEnding)
    }

    /// The heading of the block, which also tells the language of a block already in a file.
    private static func heading(_ language: TextLanguage) -> String {
        language.text(
            en: "## Vault structure", cs: "## Struktura vaultu", de: "## Struktur des Vaults",
            es: "## Estructura de la bóveda", fr: "## Structure du coffre")
    }

    private static func folderCell(_ path: String) -> String {
        ExcludedFoldersBlock.codeSpan(path + "/").replacingOccurrences(of: "|", with: "\\|")
    }

    private static func table(_ layout: Layout, _ language: TextLanguage) -> [String] {
        var lines = [
            language.text(
                en: "| Folder | Role | What belongs there | What you may do |",
                cs: "| Složka | Role | Co do ní patří | Co v ní smíš |",
                de: "| Ordner | Rolle | Was hineingehört | Was du darfst |",
                es: "| Carpeta | Función | Qué va ahí | Qué puedes hacer |",
                fr: "| Dossier | Rôle | Ce qu’il doit contenir | Ce que tu peux faire |"),
            "|---|---|---|---|",
        ]
        lines += workRows(layout, language) + storageRows(layout, language)
        return lines + [""]
    }

    private static func row(_ path: String?, _ role: String, _ what: String, _ may: String) -> [String] {
        path.map { ["| \(folderCell($0)) | \(role) | \(what) | \(may) |"] } ?? []
    }

    /// The folders of the things in progress.
    private static func workRows(_ layout: Layout, _ language: TextLanguage) -> [String] {
        var lines = row(
            layout.inbox,
            language.text(en: "Inbox", cs: "Inbox", de: "Inbox", es: "Bandeja de entrada", fr: "Boîte de réception"),
            language.text(
                en: "unprocessed things", cs: "nezpracované věci", de: "Unbearbeitetes", es: "cosas sin procesar",
                fr: "éléments non traités"),
            language.text(
                en: "write here when you do not know where; delete nothing",
                cs: "zapisovat, když nevíš kam; nic odtud nemazat",
                de: "hierher schreiben, wenn du nicht weißt, wohin; nichts löschen",
                es: "escribir aquí cuando no sepas dónde; no eliminar nada",
                fr: "écrire ici quand tu ne sais pas où\u{202F}; ne rien supprimer"))
        lines += row(
            layout.projects,
            language.text(en: "Projects", cs: "Projekty", de: "Projekte", es: "Proyectos", fr: "Projets"),
            language.text(
                en: "one note (or folder) per project with a goal and a deadline",
                cs: "jedna poznámka (nebo složka) na projekt s cílem a termínem",
                de: "eine Notiz (oder ein Ordner) pro Projekt mit Ziel und Frist",
                es: "una nota (o carpeta) por proyecto, con un objetivo y una fecha límite",
                fr: "une note (ou un dossier) par projet, avec un objectif et une échéance"),
            language.text(
                en: "create and change only when asked", cs: "zakládat a měnit jen na pokyn",
                de: "nur auf Anweisung anlegen und ändern", es: "crear y cambiar solo cuando te lo pida",
                fr: "créer et modifier seulement sur demande"))
        lines += row(
            layout.areas, language.text(en: "Areas", cs: "Oblasti", de: "Bereiche", es: "Áreas", fr: "Domaines"),
            language.text(
                en: "long-term areas, each with an index note", cs: "dlouhodobé oblasti, v každé rozcestník oblasti",
                de: "langfristige Bereiche, jeder mit einer Übersichtsnotiz",
                es: "áreas a largo plazo, cada una con una nota índice",
                fr: "domaines à long terme, chacun avec une note d’index"),
            language.text(
                en: "read; extend the index note when asked", cs: "číst, doplňovat rozcestník na pokyn",
                de: "lesen; die Übersichtsnotiz auf Anweisung ergänzen",
                es: "leer; ampliar la nota índice cuando te lo pida",
                fr: "lire\u{202F}; compléter la note d’index sur demande"
            ))
        return lines
    }

    /// The folders of what is kept, the daily notes and the templates.
    private static func storageRows(_ layout: Layout, _ language: TextLanguage) -> [String] {
        let readOnly = language.text(
            en: "read only", cs: "jen číst", de: "nur lesen", es: "solo leer", fr: "lecture seule")
        var lines = row(
            layout.resources,
            language.text(en: "Resources", cs: "Zdroje", de: "Ressourcen", es: "Recursos", fr: "Ressources"),
            language.text(
                en: "reference material", cs: "referenční materiál", de: "Nachschlagematerial",
                es: "material de consulta", fr: "documents de référence"),
            readOnly)
        lines += row(
            layout.archive, language.text(en: "Archive", cs: "Archiv", de: "Archiv", es: "Archivadas", fr: "Archives"),
            language.text(
                en: "finished projects and inactive things", cs: "dokončené projekty a neaktivní věci",
                de: "abgeschlossene Projekte und Inaktives", es: "proyectos terminados y cosas inactivas",
                fr: "projets terminés et éléments inactifs"),
            language.text(
                en: "move things here only when asked or after I confirm",
                cs: "přesouvat sem jen na pokyn nebo po potvrzení",
                de: "nur auf Anweisung oder nach meiner Bestätigung hierher verschieben",
                es: "mover cosas aquí solo cuando te lo pida o tras mi confirmación",
                fr: "y déplacer des éléments seulement sur demande ou après ma confirmation"))
        lines += row(
            layout.journal,
            language.text(
                en: "Daily notes", cs: "Denní poznámky", de: "Tagesnotizen", es: "Notas diarias",
                fr: "Notes quotidiennes"),
            language.text(
                en: "daily notes, named by the format in the settings",
                cs: "denní poznámky, pojmenované podle formátu z nastavení",
                de: "Tagesnotizen, benannt nach dem Format aus den Einstellungen",
                es: "notas diarias, con el nombre según el formato de los ajustes",
                fr: "notes quotidiennes, nommées selon le format des réglages"),
            language.text(
                en: "write to today's note when I ask", cs: "psát do dnešní poznámky, když o to požádám",
                de: "in die Tagesnotiz von heute schreiben, wenn ich darum bitte",
                es: "escribir en la nota de hoy cuando te lo pida",
                fr: "écrire dans la note du jour quand je le demande"))
        if layout.hasRoles {
            lines += row(
                layout.templates,
                language.text(en: "Templates", cs: "Šablony", de: "Vorlagen", es: "Plantillas", fr: "Modèles"),
                language.text(
                    en: "note templates", cs: "šablony poznámek", de: "Vorlagen für Notizen", es: "plantillas de notas",
                    fr: "modèles de notes"),
                readOnly)
        }
        return lines
    }

    private static func taskLines(_ layout: Layout, _ language: TextLanguage) -> [String] {
        var lines = [
            language.text(
                en: "### Where to put a new task", cs: "### Kam zapsat nový úkol",
                de: "### Wohin eine neue Aufgabe gehört", es: "### Dónde poner una tarea nueva",
                fr: "### Où placer une nouvelle tâche"), "",
        ]
        var steps = [
            language.text(
                en: "the note the task belongs to", cs: "poznámka, ke které úkol patří",
                de: "die Notiz, zu der die Aufgabe gehört", es: "la nota a la que pertenece la tarea",
                fr: "la note à laquelle la tâche appartient")
        ]
        switch (layout.projects, layout.areas) {
        case (let proj?, let area?):
            steps.append(
                language.text(
                    en:
                        "the note of the project (\(folderCell(proj))) or the index note of the area (\(folderCell(area)))",
                    cs: "poznámka projektu (\(folderCell(proj))) nebo rozcestník oblasti (\(folderCell(area)))",
                    de:
                        "die Notiz des Projekts (\(folderCell(proj))) oder die Übersichtsnotiz des Bereichs (\(folderCell(area)))",
                    es: "la nota del proyecto (\(folderCell(proj))) o la nota índice del área (\(folderCell(area)))",
                    fr: "la note du projet (\(folderCell(proj))) ou la note d’index du domaine (\(folderCell(area)))")
            )
        case (let proj?, nil):
            steps.append(
                language.text(
                    en: "the note of the project (\(folderCell(proj)))", cs: "poznámka projektu (\(folderCell(proj)))",
                    de: "die Notiz des Projekts (\(folderCell(proj)))",
                    es: "la nota del proyecto (\(folderCell(proj)))", fr: "la note du projet (\(folderCell(proj)))"))
        case (nil, let area?):
            steps.append(
                language.text(
                    en: "the index note of the area (\(folderCell(area)))",
                    cs: "rozcestník oblasti (\(folderCell(area)))",
                    de: "die Übersichtsnotiz des Bereichs (\(folderCell(area)))",
                    es: "la nota índice del área (\(folderCell(area)))",
                    fr: "la note d’index du domaine (\(folderCell(area)))"))
        case (nil, nil): break
        }
        if let inbox = layout.inbox {
            steps.append(
                language.text(
                    en: "the inbox (\(folderCell(inbox)))", cs: "Inbox (\(folderCell(inbox)))",
                    de: "die Inbox (\(folderCell(inbox)))", es: "la bandeja de entrada (\(folderCell(inbox)))",
                    fr: "la boîte de réception (\(folderCell(inbox)))"))
        }
        lines += steps.enumerated().map { "\($0.offset + 1). \($0.element)" }
        lines.append("")
        lines.append(
            language.text(
                en: "Write the task in the format of the section \u{201C}Tasks\u{201D} of this file "
                    + "(the tool `add_task` keeps the line valid). "
                    + "If you cannot tell where it belongs, ask.",
                cs: "Úkol zapiš ve formátu ze sekce „Tasks“ tohoto souboru (nástroj `add_task` drží řádek platný). "
                    + "Nevíš-li, kam patří, zeptej se.",
                de: "Schreibe die Aufgabe im Format des Abschnitts „Tasks“ dieser Datei "
                    + "(das Werkzeug `add_task` hält die Zeile gültig). "
                    + "Weißt du nicht, wohin sie gehört, frag nach.",
                es: "Escribe la tarea en el formato de la sección “Tasks” de este archivo "
                    + "(la herramienta `add_task` mantiene la línea válida). " + "Si no sabes dónde va, pregunta.",
                fr: "Écris la tâche au format de la section «\u{00A0}Tasks\u{00A0}» de ce fichier "
                    + "(l’outil `add_task` garde la ligne valide). " + "Si tu ne sais pas où elle va, demande-le-moi.")
        )
        return lines + [""]
    }

    private static func projectLines(_ layout: Layout, _ language: TextLanguage) -> [String] {
        guard let projects = layout.projects else { return [] }
        var lines = [
            language.text(
                en: "### Projects", cs: "### Projekt", de: "### Projekte", es: "### Proyectos", fr: "### Projets"), "",
        ]
        let area = language.text(en: "area", cs: "oblast", de: "Bereich", es: "área", fr: "domaine")
        let keys = "`type: project`, `status: active`" + (layout.areas == nil ? "" : ", `area: <\(area)>`")
        lines.append(
            language.text(
                en: "- A project is a note \(ExcludedFoldersBlock.codeSpan(projects + "/Project name.md")) "
                    + "(a bigger project may have a folder with a note of the same name inside). "
                    + "The name is short and clear; the goal and the deadline go at the top of the text.",
                cs: "- Projekt je poznámka \(ExcludedFoldersBlock.codeSpan(projects + "/Název projektu.md")) "
                    + "(větší projekt může mít složku se stejnou poznámkou uvnitř). "
                    + "Název je krátký a výstižný; cíl a termín patří na začátek textu.",
                de: "- Ein Projekt ist eine Notiz \(ExcludedFoldersBlock.codeSpan(projects + "/Projektname.md")) "
                    + "(ein größeres Projekt kann einen Ordner mit einer gleichnamigen Notiz darin haben). "
                    + "Der Name ist kurz und klar; Ziel und Frist stehen am Anfang des Textes.",
                es: "- Un proyecto es una nota \(ExcludedFoldersBlock.codeSpan(projects + "/Nombre del proyecto.md")) "
                    + "(un proyecto más grande puede tener una carpeta con una nota del mismo nombre dentro). "
                    + "El nombre es corto y claro; el objetivo y la fecha límite van al principio del texto.",
                fr: "- Un projet est une note \(ExcludedFoldersBlock.codeSpan(projects + "/Nom du projet.md")) "
                    + "(un projet plus grand peut avoir un dossier contenant une note du même nom). "
                    + "Le nom est court et clair\u{202F}; l’objectif et l’échéance vont au début du texte.")
        )
        lines.append(
            language.text(
                en: "- Frontmatter: \(keys); `status: done` when finished.",
                cs: "- Frontmatter: \(keys); po dokončení `status: done`.",
                de: "- Frontmatter: \(keys); nach dem Abschluss `status: done`.",
                es: "- Frontmatter: \(keys); `status: done` al terminar.",
                fr: "- Frontmatter\u{00A0}: \(keys)\u{202F}; `status: done` une fois terminé."))
        if let archive = layout.archive {
            lines.append(
                language.text(
                    en: "- Move a finished or abandoned project to \(folderCell(archive)), but only after I confirm.",
                    cs: "- Dokončený nebo opuštěný projekt přesuň do \(folderCell(archive)), ale až po mém potvrzení.",
                    de: "- Verschiebe ein abgeschlossenes oder aufgegebenes Projekt nach \(folderCell(archive)), "
                        + "aber erst nach meiner Bestätigung.",
                    es:
                        "- Mueve un proyecto terminado o abandonado a \(folderCell(archive)), pero solo después de que yo lo confirme.",
                    fr:
                        "- Déplace un projet terminé ou abandonné vers \(folderCell(archive)), mais seulement après ma confirmation."
                ))
        }
        return lines + [""]
    }

    private static func reviewLines(_ layout: Layout, _ language: TextLanguage) -> [String] {
        var items: [String] = []
        if let inbox = layout.inbox {
            items.append(
                language.text(
                    en: "unprocessed things in \(folderCell(inbox))", cs: "nezpracované věci v \(folderCell(inbox))",
                    de: "Unbearbeitetes in \(folderCell(inbox))", es: "cosas sin procesar en \(folderCell(inbox))",
                    fr: "éléments non traités dans \(folderCell(inbox))"))
        }
        if layout.projects != nil {
            items.append(
                language.text(
                    en: "projects in progress (`status: active`)", cs: "rozpracované projekty (`status: active`)",
                    de: "laufende Projekte (`status: active`)", es: "proyectos en curso (`status: active`)",
                    fr: "projets en cours (`status: active`)"))
        }
        items.append(
            language.text(
                en: "tasks past their due date", cs: "úkoly po termínu", de: "überfällige Aufgaben",
                es: "tareas vencidas", fr: "tâches en retard"))
        var lines = [
            language.text(
                en: "### Review", cs: "### Revize", de: "### Durchsicht", es: "### Revisión", fr: "### Revue"), "",
        ]
        lines.append(
            language.text(
                en: "When I ask for a review, go through: " + items.joined(separator: "; ") + ".",
                cs: "Když tě požádám o revizi, projdi: " + items.joined(separator: "; ") + ".",
                de: "Wenn ich um eine Durchsicht bitte, geh Folgendes durch: " + items.joined(separator: "; ") + ".",
                es: "Cuando te pida una revisión, repasa: " + items.joined(separator: "; ") + ".",
                fr: "Quand je demande une revue, vérifie\u{00A0}: " + items.joined(separator: "\u{202F}; ") + "."))
        lines.append(
            language.text(
                en: "Delete or move nothing without my confirmation; propose what and where.",
                cs: "Nic přitom nemaž ani nepřesouvej bez mého potvrzení; navrhni, co a kam.",
                de: "Lösche und verschiebe dabei nichts ohne meine Bestätigung; schlage vor, was und wohin.",
                es: "No elimines ni muevas nada sin mi confirmación; propón qué y adónde.",
                fr:
                    "Ne supprime et ne déplace rien sans ma confirmation\u{202F}; propose ce qu’il faut supprimer ou déplacer, et où."
            ))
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
    public static func language(in text: String) -> TextLanguage? {
        guard case .found(let range) = markerRange(in: text) else { return nil }
        return TextLanguage.allCases.first { text[range].contains(heading($0)) } ?? .english
    }

    /// The text with the block replaced by the one of `layout`, or removed when `layout` has no roles; `nil` when
    /// there is no (or a damaged) block.
    static func replacingBlock(in text: String, layout: Layout, language: TextLanguage) -> String? {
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
    static func appendingBlock(to text: String, layout: Layout, language: TextLanguage) -> String {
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
