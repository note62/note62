import Foundation
import Testing

@testable import EditorKit

@MainActor @Suite struct OvertakenWriteTests {
    @Test func resolvingBeforeTheWriteEndsKeepsTheChosenText() {
        let (session, buffer, recorder, _) = makeSession("base")
        type(session, buffer, " local")
        session.flush()
        guard let request = recorder.saves.first else { return }
        session.externalChange("base other")
        session.resolveConflict(.useDisk)
        session.didSave(request)
        #expect(buffer.text == "base other")
        #expect(session.baseline == "base other")
        #expect(!session.isDirty)
        #expect(recorder.saves.count == 1)
    }

    @Test func keepingTheLocalTextBeforeTheWriteEndsWritesAgain() {
        let (session, buffer, recorder, _) = makeSession("base")
        type(session, buffer, " local")
        session.flush()
        guard let request = recorder.saves.first else { return }
        session.externalChange("base other")
        session.resolveConflict(.keepLocal)
        session.didSave(request)
        #expect(session.isDirty)
        #expect(recorder.saves.map(\.text) == ["base local", "base local"])
        #expect(Set(recorder.saves.map(\.token)).count == 2)
        guard let second = recorder.saves.last else { return }
        session.didSave(second)
        #expect(!session.isDirty)
        #expect(session.baseline == "base local")
    }

    @Test func aWriteThatLandsDuringAConflictUpdatesTheConflict() {
        let (session, buffer, recorder, _) = makeSession("base")
        type(session, buffer, " local")
        session.flush()
        guard let request = recorder.saves.first else { return }
        type(session, buffer, "!")
        guard case .conflict(let first) = session.externalChange("base other") else {
            Issue.record("no conflict")
            return
        }
        #expect(first.disk == "base other")
        // The write that was out lands on the disk; the watcher reports it. It is not an echo of the current text.
        let result = session.externalChange(request.text)
        #expect(result == .conflict(ExternalConflict(base: "base", local: "base local!", disk: "base local")))
        #expect(session.conflict?.disk == "base local")
    }

    @Test func aResultForAnotherRequestIsIgnored() {
        let (session, buffer, recorder, _) = makeSession("base")
        type(session, buffer, "1")
        session.flush()
        guard let first = recorder.saves.first else { return }
        session.didSave(first)
        type(session, buffer, "2")
        session.flush()
        // The result of the first request comes again, late: it is not the current write.
        session.didSave(first)
        #expect(session.isDirty)
        #expect(session.baseline == "base1")
    }
}

/// Every order of a few events, with the invariants of the session: the text of the user is never lost, and a
/// note is not clean while it differs from the disk.
@MainActor @Suite struct EventOrderTests {
    enum Event: CaseIterable {
        case edit, flush, externalNew, externalSame, resolveKeep, resolveDisk, write, acknowledge, fail, reattach
    }

    /// The session, its view and a model of the file the app writes to.
    @MainActor final class World {
        let session: EditorSession
        var buffer = StringBuffer()
        var disk: String
        /// The writes the session asked for; `written` ones are on the disk and wait for `didSave`.
        var outstanding: [(request: SaveRequest, written: Bool)] = []
        /// What the user typed and is still owed to the disk.
        var typed: [String] = []
        var counter = 0

        init(_ text: String) {
            session = EditorSession(text: text, clock: ManualClock())
            disk = text
            session.attach(buffer)
            session.onEvent = { [weak self] event in
                if case .saveRequested(let request) = event { self?.outstanding.append((request, false)) }
            }
        }

        func receiveFromDisk() {
            let wasClean = !session.isDirty
            session.externalChange(disk)
            // A clean note takes the disk text: what was typed before is in the file or gone with it.
            if wasClean { typed = [] }
        }

        func perform(_ event: Event) {
            switch event {
            case .edit:
                counter += 1
                let marker = "<\(counter)>"
                buffer.text += marker
                session.userDidEdit()
                typed.append(marker)
            case .flush:
                session.flush()
            case .externalNew:
                counter += 1
                disk = "disk\(counter)"
                receiveFromDisk()
            case .externalSame:
                disk = buffer.text
                receiveFromDisk()
            case .resolveKeep:
                session.resolveConflict(.keepLocal)
            case .resolveDisk:
                if session.conflict != nil { typed = [] }
                session.resolveConflict(.useDisk)
            case .write:
                // The oldest write reaches the disk, and the watcher reports the file; the app has not told the
                // session yet that the write ended.
                guard let index = outstanding.firstIndex(where: { !$0.written }) else { return }
                outstanding[index].written = true
                disk = outstanding[index].request.text
                receiveFromDisk()
            case .acknowledge:
                guard let index = outstanding.firstIndex(where: { $0.written }) else { return }
                session.didSave(outstanding.remove(at: index).request)
            case .fail:
                guard let index = outstanding.firstIndex(where: { !$0.written }) else { return }
                session.saveFailed(outstanding.remove(at: index).request)
            case .reattach:
                session.detach()
                buffer = StringBuffer()
                session.attach(buffer)
            }
        }

        /// The app finishes every write, reports the disk, lets the user keep the local text and saves again.
        func settle() {
            for _ in 0..<8 {
                while !outstanding.isEmpty {
                    perform(.write)
                    perform(.acknowledge)
                }
                receiveFromDisk()
                if session.conflict != nil { perform(.resolveKeep) }
                session.flush()
                if outstanding.isEmpty, session.conflict == nil, !session.isDirty { break }
            }
            while !outstanding.isEmpty {
                perform(.write)
                perform(.acknowledge)
            }
        }
    }

    private func sequences(length: Int) -> [[Event]] {
        var result: [[Event]] = [[]]
        for _ in 0..<length { result = result.flatMap { prefix in Event.allCases.map { prefix + [$0] } } }
        return result
    }

    @Test func noOrderOfEventsLosesTheTextOrLeavesADirtyDifferenceUnnoticed() {
        for length in 1...5 {
            for events in sequences(length: length) {
                let world = World("base")
                for event in events {
                    world.perform(event)
                    // A clean note with nothing outstanding has what the disk has.
                    if !world.session.isDirty, world.session.conflict == nil, world.outstanding.isEmpty {
                        #expect(world.buffer.text == world.disk, "\(events): clean but differs after \(event)")
                    }
                    if let conflict = world.session.conflict {
                        #expect(world.session.isDirty, "\(events): a conflict on a clean note after \(event)")
                        #expect(conflict.disk == world.disk, "\(events): the conflict shows an old disk after \(event)")
                    }
                }
                world.settle()
                #expect(!world.session.isDirty, "\(events): still unsaved after settling")
                #expect(world.session.conflict == nil, "\(events): conflict left")
                #expect(world.buffer.text == world.disk, "\(events): buffer \(world.buffer.text) disk \(world.disk)")
                for marker in world.typed {
                    #expect(world.buffer.text.contains(marker), "\(events): lost \(marker)")
                }
            }
        }
    }
}
