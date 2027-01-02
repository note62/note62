import EditorKit
import SharedUI
import SwiftUI
import TasksKit
import ThemeKit
import ViewsKit

/// What the note column shows: the open view (docs/18), otherwise the note.
struct NoteOrView: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode

    var body: some View {
        column.modifier(TagOpening(session: session))
    }

    @ViewBuilder private var column: some View {
        if let model = session.openView {
            OpenViewScreen(session: session, model: model)
                .id(model.id)
        } else {
            NoteColumn(session: session, host: host, mode: $mode)
                .toolbar {
                    if session.hasViewBehindNote {
                        FlatToolbarItem(placement: .topBarLeading) {
                            Button {
                                session.goBack()
                            } label: {
                                Label("Back to View", icon: .chevronLeft)
                            }
                        }
                    }
                }
        }
    }
}

/// The view of the session: the session keeps it up to date, and a tap on a card or a row opens the note in its place.
private struct OpenViewScreen: View {
    let session: VaultSession
    let model: ViewPanelModel

    var body: some View {
        ViewContent(model: model) { path, line in
            // The view covers the note column, so the note under it counts as opened again.
            session.openFromList(path, besideList: true) {
                session.open(path, line: line.map { .disk(DiskLine($0)) })
            }
        }
        .toolbar {
            FlatToolbarItem(placement: .topBarTrailing) { AgentToolbarButton() }
            // A view opened from a note goes back to it; the system back only leaves the column.
            if session.canGoBack {
                FlatToolbarItem(placement: .topBarLeading) {
                    Button {
                        session.goBack()
                    } label: {
                        Label("Back", icon: .chevronLeft)
                    }
                }
            }
        }
    }
}

/// A view that the caller keeps itself (the board of the tasks tab of the phone): it is evaluated again when the
/// index changes.
struct DetachedViewScreen: View {
    let session: VaultSession
    let model: ViewPanelModel
    /// The name of the row it was opened from.
    let title: String
    let open: (String, Int?) -> Void

    var body: some View {
        ViewContent(model: model, title: title, open: open)
            // A new day changes what is overdue and the date a task is completed on.
            .task(id: [session.indexRevision, session.dayRevision, session.savedViewsRevision]) {
                await session.reload(detached: model)
            }
    }
}

/// The header of a view, its failures and its table, board or calendar.
struct ViewContent: View {
    let model: ViewPanelModel
    /// The title of the bar, the one of the view without it.
    var title: String?
    /// Opens the note at the path, on the line of the task when there is one.
    let open: (String, Int?) -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            if let failure = model.actionFailure {
                HStack(spacing: 8) {
                    AppIconView(.alert).foregroundStyle(palette.dangerText)
                    Text(ViewMessages.failure(failure)).font(.footnote)
                    Spacer(minLength: 0)
                    Button {
                        model.dismissFailure()
                    } label: {
                        AppIconView(.close).frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Dismiss"))
                }
                .foregroundStyle(palette.text)
                .padding(.leading, 14)
                .background(palette.chrome)
                ThinDivider(palette: palette)
            }
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background)
        .navigationTitle(title ?? model.title)
        .flatBar()
        .navigationBarTitleDisplayMode(.inline)
        // A saved view deleted elsewhere stays shown, as on the Mac.
        .toolbar {
            if model.isNotSaved && model.hasBeenSaved {
                FlatToolbarItem(placement: .topBarTrailing) {
                    Text(ViewSaveState.notSaved.label ?? "").font(.footnote).foregroundStyle(palette.muted)
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let failure = model.loadFailure {
            ContentUnavailableView(
                "The view cannot be shown", icon: .alert, description: Text(ViewMessages.load(failure)))
        } else {
            switch model.result {
            case .table(let table)?:
                ViewTableContent(model: model, table: table, open: open)
            case .kanban(let board)?:
                ViewBoardContent(model: model, board: board, open: open)
            case .calendar?:
                if let calendar = model.displayedCalendar {
                    ViewCalendarContent(model: model, calendar: calendar, open: open)
                }
            case nil:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
