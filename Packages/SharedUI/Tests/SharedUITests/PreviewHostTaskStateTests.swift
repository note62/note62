import MarkdownKit
import PreviewKit
import TasksKit
import Testing

@testable import SharedUI

/// The states of the context menu of the preview reach the editor and the views as the same states.
@MainActor
@Suite struct PreviewHostTaskStateTests {
    @Test func everyMenuStateMapsToTheMatchingMarkerAndTaskState() {
        let expected: [PreviewTaskState: (TaskMarkerState, TaskState)] = [
            .open: (.open, .open), .progress: (.inProgress, .inProgress), .done: (.done, .done),
            .cancelled: (.cancelled, .cancelled), .postponed: (.postponed, .postponed),
        ]
        #expect(expected.count == PreviewTaskState.allCases.count)
        for state in PreviewTaskState.allCases {
            #expect(PreviewHost.markerState(state) == expected[state]?.0)
            #expect(PreviewHost.taskState(state) == expected[state]?.1)
        }
    }
}
