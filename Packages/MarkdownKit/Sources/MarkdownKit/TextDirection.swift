/// The direction a paragraph of a note is written in (docs/02, "Text direction"). Nothing in the file says it: it follows
/// from the text, paragraph by paragraph, the same way in the editor and in the preview (`Web/src/direction.js`; both
/// are tested against `Web/test/fixtures/text-direction.json`).
public enum TextDirection: String, Sendable, Equatable {
    case leftToRight = "ltr"
    case rightToLeft = "rtl"

    /// The direction of a paragraph, or `nil` when it has no letter of a direction (empty, numbers, punctuation), so
    /// it follows the block around it.
    ///
    /// The words decide, not the first letter: a word goes with the direction most of its letters have, and the
    /// paragraph goes with the direction most of its words have (`iPhone 15 هو جهاز رائع` is right to left). A tie
    /// goes to the direction of the first such letter.
    public static func of(_ text: some StringProtocol) -> TextDirection? {
        Tally(text).direction
    }

    /// Whether the text has a letter written right to left. A text without one is laid out as it always was.
    public static func hasRightToLeftLetter(_ text: some StringProtocol) -> Bool {
        text.unicodeScalars.contains { $0.value >= 0x0590 && Tally.strongDirection($0) == .rightToLeft }
    }

    /// The words of each direction in a text, which add up over the paragraphs of a block (a list, a quote).
    public struct Tally: Sendable, Equatable {
        public var rightToLeftWords = 0
        public var leftToRightWords = 0
        /// The direction of the first letter that has one.
        public var first: TextDirection?

        public init() {}

        public init(_ text: some StringProtocol) {
            var right = 0
            var left = 0
            var wordFirst: TextDirection?
            func endWord() {
                if right > left || (right == left && wordFirst == .rightToLeft && right > 0) {
                    rightToLeftWords += 1
                } else if left > 0 {
                    leftToRightWords += 1
                }
                right = 0
                left = 0
                wordFirst = nil
            }
            for scalar in text.unicodeScalars {
                if scalar.properties.isWhitespace {
                    endWord()
                    continue
                }
                guard let direction = Self.strongDirection(scalar) else { continue }
                if direction == .rightToLeft { right += 1 } else { left += 1 }
                if wordFirst == nil { wordFirst = direction }
                if first == nil { first = direction }
            }
            endWord()
        }

        public mutating func add(_ other: Tally) {
            rightToLeftWords += other.rightToLeftWords
            leftToRightWords += other.leftToRightWords
            if first == nil { first = other.first }
        }

        public var direction: TextDirection? {
            if rightToLeftWords > leftToRightWords { return .rightToLeft }
            if leftToRightWords > rightToLeftWords { return .leftToRight }
            return rightToLeftWords > 0 ? first : nil
        }

        /// A letter written right to left (Hebrew, Arabic, Syriac, Thaana, N'Ko, … and their presentation forms), a
        /// letter written left to right (any other), or `nil` for what is not a letter (digits, marks, punctuation).
        static func strongDirection(_ scalar: Unicode.Scalar) -> TextDirection? {
            let value = scalar.value
            // the common case first: ASCII
            if value < 0x80 {
                return (value >= 65 && value <= 90) || (value >= 97 && value <= 122) ? .leftToRight : nil
            }
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: break
            default: return nil
            }
            return isRightToLeftBlock(value) ? .rightToLeft : .leftToRight
        }

        static func isRightToLeftBlock(_ value: UInt32) -> Bool {
            (0x0590...0x08FF).contains(value) || (0xFB1D...0xFDFF).contains(value)
                || (0xFE70...0xFEFF).contains(value) || (0x10800...0x10FFF).contains(value)
                || (0x1E800...0x1EFFF).contains(value)
        }
    }
}
