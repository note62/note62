import SwiftUI
import Testing

@testable import ThemeKit

struct SystemTextSizeTests {
    @Test func theDefaultSizeOfTheSystemChangesNothing() {
        #expect(SystemTextSize.editorPoints(for: .large) == 16)
        #expect(SystemTextSize.previewPixels(for: .large) == 15)
    }

    @Test func theSmallestAndTheLargestSize() {
        #expect(SystemTextSize.editorPoints(for: .xSmall) == 13)
        #expect(SystemTextSize.previewPixels(for: .xSmall) == 12)
        #expect(SystemTextSize.editorPoints(for: .accessibility5) == 50)
        #expect(SystemTextSize.previewPixels(for: .accessibility5) == 47)
    }

    @Test func everyStepOfTheSystemIsLargerThanTheOneBefore() {
        let sizes = DynamicTypeSize.allCases
        for (smaller, larger) in zip(sizes, sizes.dropFirst()) {
            #expect(SystemTextSize.editorPoints(for: smaller) < SystemTextSize.editorPoints(for: larger))
            #expect(SystemTextSize.previewPixels(for: smaller) < SystemTextSize.previewPixels(for: larger))
        }
    }

    @Test func theTextSizeOfTheSettingsScalesTheSystemOne() {
        #expect(SystemTextSize.editorPoints(for: .large, textSize: TextSize.default) == 16)
        #expect(SystemTextSize.previewPixels(for: .large, textSize: TextSize.default) == 15)
        #expect(SystemTextSize.editorPoints(for: .large, textSize: 20) == 25)
        #expect(SystemTextSize.editorPoints(for: .large, textSize: 11) == 14)
        #expect(SystemTextSize.editorPoints(for: .accessibility5, textSize: 20) == 77)
        // An unusable stored value is the default, not a tiny or a huge text.
        #expect(SystemTextSize.editorPoints(for: .large, textSize: .nan) == 16)
    }
}
