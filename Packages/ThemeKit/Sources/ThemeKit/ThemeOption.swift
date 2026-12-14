import Foundation

/// A stored value of an option. Stored by the app separately from the theme (keyed by option id), so that
/// updating a theme never overwrites what the user chose. A value of the wrong type for its option is ignored.
public enum OptionValue: Sendable, Equatable, Codable {
    case bool(Bool)
    case number(Double)
    case string(String)
    case strings([String])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else {
            self = .strings(try container.decode([String].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .strings(let value): try container.encode(value)
        }
    }
}

/// A user-adjustable option of a theme (`options` in `theme.json`).
public struct ThemeOption: Sendable, Equatable {
    /// An entry of a `select` option.
    public struct Choice: Sendable, Equatable {
        public var id: String
        public var label: ThemeText
    }

    public enum Kind: Sendable, Equatable {
        case toggle(default: Bool)
        case slider(min: Double, max: Double, step: Double?, default: Double)
        case color(default: RGBA)
        case select(choices: [Choice], default: String)
        /// A list of folders (paths relative to the vault).
        case folders(default: [String])
    }

    /// Letters and digits, starting with a letter (`chromeAmount`).
    public var id: String
    public var label: ThemeText
    /// A short explanation shown under the control (`description` in `theme.json`), if the theme gives one.
    public var hint: ThemeText?
    public var kind: Kind

    /// The longest `description` of an option.
    public static let maxHintLength = 300

    public init(id: String, label: ThemeText, hint: ThemeText? = nil, kind: Kind) {
        self.id = id
        self.label = label
        self.hint = hint
        self.kind = kind
    }

    /// The value used until the user changes it.
    public var defaultValue: OptionValue {
        switch kind {
        case .toggle(let value): .bool(value)
        case .slider(_, _, _, let value): .number(value)
        case .color(let value): .string(value.hex)
        case .select(_, let value): .string(value)
        case .folders(let value): .strings(value)
        }
    }

    /// The limit of the number of entries of a `folders` value.
    public static let maxFolders = 1000

    /// `stored` checked against this option: a value of the wrong type or out of its domain gives `nil`; a slider
    /// value is clamped to its range, a color is normalized to `#RRGGBB`, folders are deduplicated.
    public func validated(_ stored: OptionValue) -> OptionValue? {
        switch (kind, stored) {
        case (.toggle, .bool):
            return stored
        case (.slider(let low, let high, _, _), .number(let value)):
            return value.isFinite ? .number(min(max(value, low), high)) : nil
        case (.color, .string(let text)):
            return RGBA(hex: text).map { .string($0.hex) }
        case (.select(let choices, _), .string(let id)):
            return choices.contains { $0.id == id } ? stored : nil
        case (.folders, .strings(let paths)):
            var seen = Set<String>()
            let unique = paths.filter { !$0.isEmpty && seen.insert($0).inserted }
            return .strings(Array(unique.prefix(ThemeOption.maxFolders)))
        default:
            return nil
        }
    }
}

/// The parser of `options`.
enum ThemeOptionParser {
    private typealias Kind = ThemeOption.Kind
    static let maxOptions = 50
    static let maxChoices = 50
    static let idCharacters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    /// Ids of the settings of the app that no theme owns (docs/14): an option with one of them is ignored.
    static let reservedIDs: Set<String> = ["boldFolders", "dimFolders"]

    static func parse(_ value: JSONValue, path: String, issues: inout Issues) -> [ThemeOption] {
        guard case .array(let items) = value else {
            issues.add(path, "expected an array, found \(value.kind)")
            return []
        }
        if items.count > maxOptions { issues.add(path, "too many options (at most \(maxOptions))") }
        var options: [ThemeOption] = []
        var ids = Set<String>()
        for (index, item) in items.prefix(maxOptions).enumerated() {
            let itemPath = "\(path)[\(index)]"
            guard let option = parseOption(item, path: itemPath, issues: &issues) else { continue }
            if reservedIDs.contains(option.id) { continue }
            if !ids.insert(option.id).inserted {
                issues.add(itemPath + ".id", "duplicate option id \(quoted(option.id))")
            }
            options.append(option)
        }
        return options
    }

    private static func parseOption(_ value: JSONValue, path: String, issues: inout Issues) -> ThemeOption? {
        guard case .object(let object) = value else {
            issues.add(path, "expected an object, found \(value.kind)")
            return nil
        }
        guard case .string(let type)? = object["type"] else {
            issues.add(path + ".type", "missing or not a string")
            return nil
        }
        let typeKeys: [String: Set<String>] = [
            "toggle": [], "slider": ["min", "max", "step"], "color": [], "select": ["choices"], "folders": [],
        ]
        guard let extra = typeKeys[type] else {
            issues.add(path + ".type", "unknown option type \(quoted(type)) (toggle, slider, color, select, folders)")
            return nil
        }
        reportUnknownKeys(
            object, allowed: Set(["id", "label", "description", "type", "default"]).union(extra), path: path,
            issues: &issues)
        let before = issues.issues.count
        let id = parseID(object["id"], path: path + ".id", issues: &issues)
        let label = parseLabel(object["label"], path: path + ".label", issues: &issues)
        let hint = parseHint(object["description"], path: path + ".description", issues: &issues)
        let kind: ThemeOption.Kind?
        switch type {
        case "toggle": kind = parseToggle(object, path: path, issues: &issues)
        case "slider": kind = parseSlider(object, path: path, issues: &issues)
        case "color": kind = parseColor(object, path: path, issues: &issues)
        case "select": kind = parseSelect(object, path: path, issues: &issues)
        default: kind = parseFolders(object, path: path, issues: &issues)
        }
        guard let id, let label, let kind, issues.issues.count == before else { return nil }
        return ThemeOption(id: id, label: label, hint: hint, kind: kind)
    }

    private static func parseID(_ value: JSONValue?, path: String, issues: inout Issues) -> String? {
        guard case .string(let id)? = value else {
            issues.add(path, "missing or not a string")
            return nil
        }
        guard let first = id.first, first.isLetter, id.count <= 64, id.allSatisfy({ idCharacters.contains($0) }) else {
            issues.add(path, "\(quoted(id)) is not valid (letters and digits, starting with a letter, at most 64)")
            return nil
        }
        return id
    }

    private static func parseLabel(_ value: JSONValue?, path: String, issues: inout Issues) -> ThemeText? {
        guard case .string(let label)? = value, !label.isEmpty, label.count <= 100 else {
            issues.add(path, "expected a non-empty string of at most 100 characters")
            return nil
        }
        if label.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            issues.add(path, "must not contain control characters")
            return nil
        }
        return .literal(label)
    }

    private static func parseHint(_ value: JSONValue?, path: String, issues: inout Issues) -> ThemeText? {
        guard let value else { return nil }
        guard case .string(let text) = value, !text.isEmpty, text.count <= ThemeOption.maxHintLength else {
            issues.add(path, "expected a non-empty string of at most \(ThemeOption.maxHintLength) characters")
            return nil
        }
        if text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            issues.add(path, "must not contain control characters")
            return nil
        }
        return .literal(text)
    }

    private static func number(_ value: JSONValue?, path: String, issues: inout Issues) -> Double? {
        guard case .number(let number)? = value, number.isFinite else {
            issues.add(path, "missing or not a finite number")
            return nil
        }
        return number
    }

    private static func parseToggle(_ object: JSONObject, path: String, issues: inout Issues) -> Kind? {
        guard case .bool(let value)? = object["default"] else {
            issues.add(path + ".default", "missing or not a boolean")
            return nil
        }
        return .toggle(default: value)
    }

    private static func parseSlider(_ object: JSONObject, path: String, issues: inout Issues) -> Kind? {
        let low = number(object["min"], path: path + ".min", issues: &issues)
        let high = number(object["max"], path: path + ".max", issues: &issues)
        let value = number(object["default"], path: path + ".default", issues: &issues)
        var step: Double?
        if let raw = object["step"] {
            step = number(raw, path: path + ".step", issues: &issues)
            if let step, step <= 0 { issues.add(path + ".step", "must be greater than 0") }
        }
        guard let low, let high, let value else { return nil }
        guard low < high else {
            issues.add(path + ".max", "must be greater than min")
            return nil
        }
        guard value >= low, value <= high else {
            issues.add(path + ".default", "must be between min and max")
            return nil
        }
        return .slider(min: low, max: high, step: step, default: value)
    }

    private static func parseColor(_ object: JSONObject, path: String, issues: inout Issues) -> Kind? {
        guard case .string(let text)? = object["default"], let color = RGBA(hex: text) else {
            issues.add(path + ".default", "expected a color (#RGB, #RRGGBB or #RRGGBBAA)")
            return nil
        }
        return .color(default: color)
    }

    private static func parseSelect(_ object: JSONObject, path: String, issues: inout Issues) -> Kind? {
        guard case .array(let items)? = object["choices"], !items.isEmpty, items.count <= maxChoices else {
            issues.add(path + ".choices", "expected a non-empty array of at most \(maxChoices) choices")
            return nil
        }
        var choices: [ThemeOption.Choice] = []
        for (index, item) in items.enumerated() {
            let itemPath = "\(path).choices[\(index)]"
            guard case .object(let entry) = item else {
                issues.add(itemPath, "expected an object, found \(item.kind)")
                continue
            }
            reportUnknownKeys(entry, allowed: ["id", "label"], path: itemPath, issues: &issues)
            let id = parseID(entry["id"], path: itemPath + ".id", issues: &issues)
            let label = parseLabel(entry["label"], path: itemPath + ".label", issues: &issues)
            if let id, let label {
                if choices.contains(where: { $0.id == id }) {
                    issues.add(itemPath + ".id", "duplicate choice id \(quoted(id))")
                }
                choices.append(ThemeOption.Choice(id: id, label: label))
            }
        }
        guard case .string(let value)? = object["default"] else {
            issues.add(path + ".default", "missing or not a string")
            return nil
        }
        guard choices.contains(where: { $0.id == value }) else {
            issues.add(path + ".default", "\(quoted(value)) is not one of the choices")
            return nil
        }
        return .select(choices: choices, default: value)
    }

    private static func parseFolders(_ object: JSONObject, path: String, issues: inout Issues) -> Kind? {
        guard case .array(let items)? = object["default"], items.count <= ThemeOption.maxFolders else {
            issues.add(path + ".default", "expected an array of at most \(ThemeOption.maxFolders) strings")
            return nil
        }
        var folders: [String] = []
        for (index, item) in items.enumerated() {
            guard case .string(let folder) = item else {
                issues.add("\(path).default[\(index)]", "expected a string, found \(item.kind)")
                continue
            }
            folders.append(folder)
        }
        return .folders(default: folders)
    }
}

/// Reports every key of `object` that is not in `allowed` (in alphabetical order).
func reportUnknownKeys(_ object: JSONObject, allowed: Set<String>, path: String, issues: inout Issues) {
    for key in object.keys.sorted() where !allowed.contains(key) {
        issues.add(joinPath(path, key), "unknown key")
    }
}
