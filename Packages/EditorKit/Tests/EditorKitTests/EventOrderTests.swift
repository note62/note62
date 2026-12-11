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
    enum Event: CaseIterable, CustomStringConvertible {
        case edit, flush, externalNew, externalSame, resolveKeep, resolveDisk, land, fail, reattach

        var description: String { "\(self)" }
    }

    /// The session, its view and a model of the file the app writes to.
    @MainActor final class World {
        let session: EditorSession
        var buffer = StringBuffer()
        var disk: String
        var outstanding: [SaveRequest] = []
        /// What the user typed and is still owed to the disk.
        var typed: [String] = []
        var counter = 0

        init(_ text: String) {
            session = EditorSession(text: text, clock: ManualClock())
            disk = text
            session.attach(buffer)
            session.onEvent = { [weak self] event in
                if case .saveRequested(let request) = event { self?.outstanding.append(request) }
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
            case .land:
                guard !outstanding.isEmpty else { return }
                let request = outstanding.removeFirst()
                disk = request.text
                session.didSave(request)
                // The watcher reports the file that was written.
                receiveFromDisk()
            case .fail:
                guard !outstanding.isEmpty else { return }
                session.saveFailed(outstanding.removeFirst())
            case .reattach:
                session.detach()
                buffer = StringBuffer()
                session.attach(buffer)
            }
        }

        /// The app finishes every write, reports the disk, lets the user keep the local text and saves again.
        func settle() {
            for _ in 0..<8 {
                while !outstanding.isEmpty { perform(.land) }
                receiveFromDisk()
                if session.conflict != nil { perform(.resolveKeep) }
                session.flush()
                if outstanding.isEmpty, session.conflict == nil, !session.isDirty { break }
            }
            while !outstanding.isEmpty { perform(.land) }
        }
    }

    private func sequences(length: Int) -> [[Event]] {
        var result: [[Event]] = [[]]
        for _ in 0..<length { result = result.flatMap { prefix in Event.allCases.map { prefix + [$0] } } }
        return result
    }

    @Test func noOrderOfEventsLosesTheTextOrLeavesADirtyDifferenceUnnoticed() {
        for length in 1...4 {
            for events in sequences(length: length) {
                let world = World("base")
                for event in events {
                    world.perform(event)
                    // A clean note with nothing outstanding has what the disk has.
                    if !world.session.isDirty, world.session.conflict == nil, world.outstanding.isEmpty {
                        #expect(world.buffer.text == world.disk, "\(events): clean but differs after \(event)")
                    }
                    if world.session.conflict != nil {
                        #expect(world.session.isDirty, "\(events): a conflict on a clean note after \(event)")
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
