import EditorKit
import SharedUI
import SwiftUI
import VaultKit

/// Tasks: the list of the views of the Mac, the tasks of one over it, and the note of a task over those.
struct PhoneTasksTab: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool
    @Binding var memory: NoteTabMemory<AppPlace>
    let newNote: NewNotePlace
    let returned: Int
    @State private var place = TasksPlace()
    /// The board, the calendar and the saved views, kept so that they come back as they were left.
    @State private var views: [TasksRoute: ViewPanelModel] = [:]
    @State private var missing = false
    @State private var unreadable = false

    var body: some View {
        NavigationStack(path: $place.path) {
            TaskViewsList(session: session, selected: place.marked, open: open)
                .phoneListSelection()
                .placeMenuButton()
                .quickCapture(session: session, newNote: newNote, place: .tasks)
                .navigationDestination(for: TasksRoute.self) { route in
                    destination(route).flatBack()
                }
        }
        .modifier(TasksDayChange(session: session, place: $place))
        .onChange(of: returned) { place.showList() }
        .onChange(of: place.path.last) { if place.path.last != .note { memory.record(nil, for: .tasks) } }
        .onChange(of: isActive) {
            if isActive, memory.path(for: .tasks) != nil, place.path.last != .note { place.path.append(.note) }
        }
        // The note of the place is gone: back to where it was opened from.
        .onChange(of: memory.path(for: .tasks)) {
            if memory.path(for: .tasks) == nil, place.path.last == .note { place.path.removeLast() }
        }
        .alert("The note no longer exists.", isPresented: $missing) { Button("OK", role: .cancel) {} }
        .alert("This view cannot be read by this version of Note62.", isPresented: $unreadable) {
            Button("OK", role: .cancel) {}
        }
    }

    @ViewBuilder private func destination(_ route: TasksRoute) -> some View {
        switch route {
        case .view(let kind):
            TasksView(
                session: session, kind: kind,
                open: { openNote($0.notePath, line: $0.line, under: [route]) },
                openHabit: { open(.habit($0.path)) }
            )
            .environment(\.taskLinkOpenedNote) {
                place.path = [route, .note]
                memory.record(session.openNotePath, for: .tasks)
            }
            .id(kind)
            .quickCapture(session: session, newNote: newNote, place: .tasks)
        case .fixed(let kind): view(route, title: TaskViewTitle.string(kind))
        case .saved(let name): view(route, title: name)
        case .habit(let habit):
            HabitDetailView(session: session, path: habit) { openNote($0, line: nil, under: [route]) }
                .id(habit)
                .navigationTitle("Habit")
                .navigationBarTitleDisplayMode(.inline)
                .flatBar()
        case .note:
            PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
        }
    }

    @ViewBuilder private func view(_ route: TasksRoute, title: String) -> some View {
        if let model = views[route] {
            DetachedViewScreen(session: session, model: model, title: title) { openNote($0, line: $1, under: [route]) }
                .id(model.id)
                .quickCapture(session: session, newNote: newNote, place: .tasks)
        }
    }

    private func open(_ route: TasksRoute) {
        switch route {
        case .fixed(let kind):
            views[route] = views[route] ?? session.detachedViewModel(kind)
        case .saved(let name):
            // A view that was deleted and saved again is another one.
            if views[route]?.name == nil { views[route] = session.detachedViewModel(saved: name) }
            guard views[route] != nil else {
                unreadable = true
                return
            }
        case .view, .habit, .note: break
        }
        place.path = [route]
    }

    /// Pushes the note on top of `below`; one note at a time, so a second tap does not push a second editor.
    private func openNote(_ notePath: String, line: Int?, under below: [TasksRoute]) {
        session.openFromList(notePath, besideList: false) {
            session.open(notePath, line: line.map { .disk(DiskLine($0)) })
        }
        if opened(notePath, in: session) {
            place.path = below + [.note]
            memory.record(session.openNotePath, for: .tasks)
        } else {
            missing = true
        }
    }
}
