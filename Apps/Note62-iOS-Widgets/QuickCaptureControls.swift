import SwiftUI
import WidgetKit

// The controls for Control Center, the Lock Screen and the Action button (docs/10). A control wants a symbol: these
// are the Lucide icons of New Note and New Task, made by scripts/make-control-symbols.swift.

struct NewNoteControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.note62.app.control.new-note") {
            ControlWidgetButton(action: QuickCaptureIntent(.newNote)) {
                Label("New Note", image: "square-pen")
            }
        }
        .displayName("New Note")
        .description("Opens Note62 in a new note.")
    }
}

struct NewTaskControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.note62.app.control.new-task") {
            ControlWidgetButton(action: QuickCaptureIntent(.newTask)) {
                Label("New Task", image: "list-todo")
            }
        }
        .displayName("New Task")
        .description("Opens Note62 to write a new task.")
    }
}
