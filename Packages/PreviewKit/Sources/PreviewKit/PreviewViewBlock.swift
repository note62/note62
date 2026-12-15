import Foundation

/// What a ```` ```view ```` block shows (docs/18): the result of its definition, already turned into text by the host
/// (values formatted, dates in the language of the user), or why the definition is wrong. The page only draws it
/// as static HTML. Paths of notes are not in the cells: an item names its note by an index into `notes`, so the
/// page looks the note up in data it got from the host and never reads it from the document (raw HTML in a note
/// could carry any path).
public struct PreviewViewBlock: Sendable, Hashable {
    /// The most rows or cards one block draws; the rest is only counted (`hidden`). A static page of tens of
    /// thousands of rows would be slower than the note is worth.
    public static let maxItems = 500

    public enum Content: Sendable, Hashable {
        /// The definition is wrong or the saved view cannot be read; the text says where and why.
        case error(String)
        case table(Table)
        case kanban(Kanban)
        case calendar(Calendar)
    }

    public struct Table: Sendable, Hashable {
        public struct Column: Sendable, Hashable {
            public var label: String
            /// Numbers are aligned to the right.
            public var isNumeric: Bool
            public init(label: String, isNumeric: Bool) {
                self.label = label
                self.isNumeric = isNumeric
            }
        }
        public struct Row: Sendable, Hashable {
            /// The note of the row, an index into `PreviewViewBlock.notes`.
            public var note: Int
            public var title: String
            public var cells: [String]
            public init(note: Int, title: String, cells: [String]) {
                self.note = note
                self.title = title
                self.cells = cells
            }
        }
        public struct Group: Sendable, Hashable {
            /// nil for a table that is not grouped.
            public var title: String?
            public var count: Int
            public var rows: [Row]
            /// One text per column (empty where the column has no total); nil without totals.
            public var totals: [String]?
            public init(title: String?, count: Int, rows: [Row], totals: [String]?) {
                self.title = title
                self.count = count
                self.rows = rows
                self.totals = totals
            }
        }
        public var columns: [Column]
        public var groups: [Group]
        public var totals: [String]?
        public var rowCount: Int
        public init(columns: [Column], groups: [Group], totals: [String]?, rowCount: Int) {
            self.columns = columns
            self.groups = groups
            self.totals = totals
            self.rowCount = rowCount
        }
    }

    public struct Kanban: Sendable, Hashable {
        public struct Card: Sendable, Hashable {
            public var note: Int
            public var title: String
            public var due: String?
            /// 1...3, 0 for none.
            public var priority: Int
            /// `open`, `progress`, `done`, `cancelled` or `postponed` for a task card, nil for a note card.
            public var state: String?
            public var tags: [String]
            public init(note: Int, title: String, due: String?, priority: Int, state: String?, tags: [String]) {
                self.note = note
                self.title = title
                self.due = due
                self.priority = priority
                self.state = state
                self.tags = tags
            }
        }
        public struct Lane: Sendable, Hashable {
            public var title: String
            public var limit: Int?
            public var isOverLimit: Bool
            public var count: Int
            public var cards: [Card]
            public init(title: String, limit: Int?, isOverLimit: Bool, count: Int, cards: [Card]) {
                self.title = title
                self.limit = limit
                self.isOverLimit = isOverLimit
                self.count = count
                self.cards = cards
            }
        }
        public var lanes: [Lane]
        public init(lanes: [Lane]) { self.lanes = lanes }
    }

    public struct Calendar: Sendable, Hashable {
        public struct Entry: Sendable, Hashable {
            public var note: Int
            public var text: String
            public var time: String?
            public var state: String
            public var priority: Int
            /// A later occurrence of a recurring task, drawn grey.
            public var isPreview: Bool
            public init(note: Int, text: String, time: String?, state: String, priority: Int, isPreview: Bool) {
                self.note = note
                self.text = text
                self.time = time
                self.state = state
                self.priority = priority
                self.isPreview = isPreview
            }
        }
        public struct Day: Sendable, Hashable {
            public var date: String
            public var number: Int
            public var isToday: Bool
            /// A day of the weeks around the month that is not in it.
            public var isOutside: Bool
            /// The daily note of the day, an index into `PreviewViewBlock.notes`.
            public var dailyNote: Int?
            public var entries: [Entry]
            public init(
                date: String, number: Int, isToday: Bool, isOutside: Bool, dailyNote: Int?, entries: [Entry]
            ) {
                self.date = date
                self.number = number
                self.isToday = isToday
                self.isOutside = isOutside
                self.dailyNote = dailyNote
                self.entries = entries
            }
        }
        public var title: String
        public var weekdays: [String]
        public var days: [Day]
        public var undated: [Entry]
        public init(title: String, weekdays: [String], days: [Day], undated: [Entry]) {
            self.title = title
            self.weekdays = weekdays
            self.days = days
            self.undated = undated
        }
    }

    public var content: Content
    /// The notes the items refer to by index.
    public var notes: [String]
    /// Rows or cards that were left out because of ``maxItems``.
    public var hidden: Int
    /// The name of the saved view the block refers to, nil for a definition written in the block.
    public var savedName: String?

    public var kind: String {
        switch content {
        case .error: "error"
        case .table: "table"
        case .kanban: "kanban"
        case .calendar: "calendar"
        }
    }

    public init(content: Content, notes: [String] = [], hidden: Int = 0, savedName: String? = nil) {
        self.content = content
        self.notes = notes
        self.hidden = hidden
        self.savedName = savedName
    }

    public init(error: String, savedName: String? = nil) {
        self.init(content: .error(error), savedName: savedName)
    }

    var json: [String: Any] {
        var result: [String: Any] = ["kind": kind, "notes": notes]
        if hidden > 0 { result["hidden"] = hidden }
        if let savedName { result["name"] = savedName }
        switch content {
        case .error(let message):
            result["error"] = message
        case .table(let table):
            result["columns"] = table.columns.map { ["label": $0.label, "numeric": $0.isNumeric] as [String: Any] }
            result["groups"] = table.groups.map { group -> [String: Any] in
                var item: [String: Any] = [
                    "count": group.count,
                    "rows": group.rows.map {
                        ["note": $0.note, "title": $0.title, "cells": $0.cells] as [String: Any]
                    },
                ]
                if let title = group.title { item["title"] = title }
                if let totals = group.totals { item["totals"] = totals }
                return item
            }
            if let totals = table.totals { result["totals"] = totals }
            result["count"] = table.rowCount
        case .kanban(let board):
            result["lanes"] = board.lanes.map { lane -> [String: Any] in
                var item: [String: Any] = [
                    "title": lane.title, "over": lane.isOverLimit, "count": lane.count,
                    "cards": lane.cards.map(Self.json),
                ]
                if let limit = lane.limit { item["limit"] = limit }
                return item
            }
        case .calendar(let calendar):
            result["title"] = calendar.title
            result["weekdays"] = calendar.weekdays
            result["days"] = calendar.days.map { day -> [String: Any] in
                var item: [String: Any] = [
                    "date": day.date, "number": day.number, "today": day.isToday, "outside": day.isOutside,
                    "entries": day.entries.map(Self.json),
                ]
                if let note = day.dailyNote { item["note"] = note }
                return item
            }
            result["undated"] = calendar.undated.map(Self.json)
        }
        return result
    }

    private static func json(_ card: Kanban.Card) -> [String: Any] {
        var item: [String: Any] = ["note": card.note, "title": card.title, "tags": card.tags]
        if let due = card.due { item["due"] = due }
        if card.priority > 0 { item["priority"] = card.priority }
        if let state = card.state { item["state"] = state }
        return item
    }

    private static func json(_ entry: Calendar.Entry) -> [String: Any] {
        var item: [String: Any] = ["note": entry.note, "text": entry.text, "state": entry.state]
        if let time = entry.time { item["time"] = time }
        if entry.priority > 0 { item["priority"] = entry.priority }
        if entry.isPreview { item["preview"] = true }
        return item
    }
}
