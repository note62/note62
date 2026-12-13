import AgentKit
import Foundation
import MarkdownKit
import Testing
import VaultKit

@testable import IntelligenceKit

/// Suggested tags, a suggested title and tasks by guided generation, over a fake model: the answers are untrusted
/// and only what is valid is proposed.
@Suite("Suggestions")
struct SuggestionTests {
    private let english = Locale(identifier: "en")

    private func runner(_ model: FakeOnDeviceModel, fallback: FixedProvider? = nil) -> QuickActionRunner {
        QuickActionRunner(onDevice: model, fallback: { fallback }, locale: english)
    }

    private func request(
        _ action: QuickAction, _ scope: QuickActionScope = .note, path: String = "Note.md",
        knownTags: [String] = [], existingNames: Set<String> = []
    ) -> QuickActionRequest {
        QuickActionRequest(
            action: action, scope: scope, path: path, summary: "S", knownTags: knownTags,
            existingNames: existingNames)
    }

    // MARK: Tags

    @Test func tagsPreferTheKnownOnesAndGoIntoANewFrontMatter() async throws {
        let env = try QuickEnv(files: ["Note.md": "# Bike service\n\nNew chain.\n"])
        let model = FakeOnDeviceModel(answer: "#cycling\n#New-Idea\nmaintenance")

        let outcome = try await runner(model).run(
            request(.suggestTags, knownTags: ["Cycling", "garden"]), proposals: env.proposals)

        #expect(outcome.proposal.status == .pending)
        #expect(
            outcome.proposal.proposedText
                == "---\ntags: [Cycling, New-Idea, maintenance]\n---\n# Bike service\n\nNew chain.\n")
        // The known tags are in the instructions; the text is only the prompt.
        #expect(model.requests[0].instructions.contains("Cycling, garden"))
        #expect(model.requests[0].prompt == "# Bike service\n\nNew chain.\n")
        // Nothing is written until the proposal is approved.
        let unchanged = try env.read("Note.md")
        #expect(unchanged == "# Bike service\n\nNew chain.\n")
    }

    @Test func tagsAreCheckedLimitedAndNotRepeated() async throws {
        let env = try QuickEnv(files: ["Note.md": "---\ntags: [garden]\n---\nText #present\n"])
        let answer = """
            1. garden
            2. Present
            - ok-one, ok_two; ok/three
            "quoted"
            9lives
            ff0000
            a b
            has space,
            Here are some tags:
            #last-one
            #sixth-one
            """
        let model = FakeOnDeviceModel(answer: answer)

        let outcome = try await runner(model).run(request(.suggestTags), proposals: env.proposals)

        // `garden` and `present` are on the note; `9lives` and the color are not tags; five at most.
        #expect(
            outcome.proposal.proposedText
                == "---\ntags: [garden, ok-one, ok_two, ok/three, quoted, last-one]\n---\nText #present\n")
        let tags = TagSuggestions.parse(answer, known: [], present: ["garden", "present"])
        #expect(tags == ["ok-one", "ok_two", "ok/three", "quoted", "last-one"])
    }

    @Test(arguments: [
        ("---\ntags:\n  - garden\n---\nText\n", "---\ntags:\n  - garden\n  - new\n---\nText\n"),
        ("---\ntags: []\n---\nText\n", "---\ntags: [new]\n---\nText\n"),
        ("---\ntitle: T\n---\nText\n", "---\ntitle: T\ntags: [new]\n---\nText\n"),
        ("---\r\ntitle: T\r\n---\r\nText\r\n", "---\r\ntitle: T\r\ntags: [new]\r\n---\r\nText\r\n"),
        ("---\nx: .nan\n---\nText\n", "---\nx: .nan\ntags: [new]\n---\nText\n"),
    ])
    func tagsExtendTheFrontMatterWithoutTouchingTheRest(_ before: String, _ after: String) throws {
        let text = try NoteTagEditor.adding(["new"], to: before)
        #expect(text == after)
        #expect(MarkdownDocument(text).frontmatter?.tags.contains("new") == true)
    }

    @Test(arguments: [
        "---\ntags: garden, kitchen\n---\nText\n",
        "---\ntags: [garden] # my tags\n---\nText\n",
        "---\ntags: [garden,\n  kitchen]\n---\nText\n",
        "---\ntitle: [unclosed\n---\nText\n",
        "---\ntitle: X\n\nText\n",
        "\u{FEFF}--- \ntitle: X\n\nText\n",
    ])
    func tagsAreNotProposedWhenTheFrontMatterCannotBeExtendedSafely(_ before: String) async throws {
        let env = try QuickEnv(files: ["Note.md": before])
        await #expect(throws: QuickActionError.frontmatterNotEditable) {
            try await runner(FakeOnDeviceModel(answer: "new")).run(request(.suggestTags), proposals: env.proposals)
        }
    }

    @Test func tagsThatYamlReadsAsBooleansAreQuoted() throws {
        for before in ["Text\n", "---\ntags: [a]\n---\nText\n", "---\ntags:\n  - a\n---\nText\n"] {
            let text = try NoteTagEditor.adding(["yes", "No", "null", "on"], to: before)
            let tags = MarkdownDocument(text).frontmatter?.tags
            #expect(tags?.suffix(4) == ["yes", "No", "null", "on"])
        }
    }

    @Test func aSentenceOfTheModelGivesNoTags() {
        let answer = "Here are some tags:\ncycling\nSure, I can help with that\n- repair, bike; chain"
        #expect(TagSuggestions.parse(answer, known: [], present: []) == ["cycling", "repair", "bike", "chain"])
    }

    @Test func aTagIsLimitedByUnicodeScalars() {
        let combining = "a" + String(repeating: "q\u{0301}", count: 25)
        #expect(combining.count == 26)
        #expect(TagSuggestions.normalized(combining) == nil)
        #expect(TagSuggestions.normalized("a" + String(repeating: "b", count: 39)) != nil)
    }

    @Test func noValidNewTagIsNoProposal() async throws {
        let env = try QuickEnv(files: ["Note.md": "---\ntags: [garden]\n---\nText\n"])
        await #expect(throws: QuickActionError.noNewTags) {
            try await runner(FakeOnDeviceModel(answer: "Garden\n123\n!!!\n#ff0000")).run(
                request(.suggestTags), proposals: env.proposals)
        }
    }

    @Test func tagsOfASelectionAreNotSupported() async throws {
        let env = try QuickEnv(files: ["Note.md": "Text\n"])
        let model = FakeOnDeviceModel(answer: "x")
        await #expect(throws: QuickActionError.unsupportedScope) {
            try await runner(model).run(request(.suggestTags, .selection("Text")), proposals: env.proposals)
        }
        #expect(model.requests.isEmpty)
    }

    @Test func tagsOfAMaliciousAnswerAreOnlyWhatIsValid() {
        let answer = "../../etc/passwd\n<script>x</script>\n#ok\nrm -rf /\n-rf"
        let tags = TagSuggestions.parse(answer, known: [], present: [])
        #expect(tags == ["ok"])
        for tag in tags { #expect(TagSuggestions.normalized(tag) == tag) }
    }

    @Test func theKnownTagsShownToTheModelAreLimited() {
        let many = (0..<500).map { "tag-number-\($0)" } + ["bad tag", "#x", "9"]
        let shown = TagSuggestions.prompted(many)
        #expect(shown.count <= TagSuggestions.maxKnown)
        #expect(shown.joined(separator: ", ").count <= TagSuggestions.maxKnownCharacters)
        #expect(!shown.contains("bad tag"))
    }

    // MARK: Title

    @Test func titleIsAValidFileNameFromTheFirstLine() async throws {
        let env = try QuickEnv(files: ["Folder/Note.md": "Fixing the bike chain.\n"])
        let model = FakeOnDeviceModel(answer: "\"Fixing: the bike / chain?\"\nA second line")

        let suggestion = try await runner(model).suggestTitle(
            request(.suggestTitle, path: "Folder/Note.md", existingNames: ["Other"]), proposals: env.proposals)

        #expect(suggestion.name == "Fixing the bike chain")
        #expect(suggestion.usedOnDevice)
        #expect(suggestion.fallback == nil)
        #expect(model.requests[0].prompt == "Fixing the bike chain.\n")
        // A suggestion changes nothing.
        let unchanged = try env.read("Folder/Note.md")
        #expect(unchanged == "Fixing the bike chain.\n")
    }

    @Test func aTitleThatCollidesGetsANumber() async throws {
        let env = try QuickEnv(files: ["Note.md": "Text\n"])
        let model = FakeOnDeviceModel(answer: "Bike Chain")

        let suggestion = try await runner(model).suggestTitle(
            request(.suggestTitle, existingNames: ["bike chain", "Bike Chain 2", "Note"]), proposals: env.proposals)

        // Case and the form of Unicode do not matter, as on the usual file systems.
        #expect(suggestion.name == "Bike Chain 3")
    }

    @Test func theSameNameAgainIsNoSuggestionButAnotherCaseIs() async throws {
        let env = try QuickEnv(files: ["Note.md": "Text\n"])
        await #expect(throws: QuickActionError.noChange) {
            try await runner(FakeOnDeviceModel(answer: "Note")).suggestTitle(
                request(.suggestTitle, existingNames: ["Note"]), proposals: env.proposals)
        }
        let suggestion = try await runner(FakeOnDeviceModel(answer: "note")).suggestTitle(
            request(.suggestTitle, existingNames: ["Note"]), proposals: env.proposals)
        #expect(suggestion.name == "note")
    }

    @Test(arguments: [
        ("# Heading style\n", "Heading style"),
        ("Title: with a colon\n", "Title with a colon"),
        ("`Code` **bold**.md\n", "Code bold"),
        ("..hidden name.\n", "hidden name"),
        ("a\tb   c\n", "a b c"),
        ("[[Link]] #tag ^id | pipe\n", "Link tag id pipe"),
        ("Ahoj světe, příliš žluťoučký kůň\n", "Ahoj světe, příliš žluťoučký kůň"),
    ])
    func titlesAreCleanedToFileNames(_ answer: String, _ expected: String) throws {
        let name = try TitleSuggestions.fileName(from: answer, current: "Other", existing: [])
        #expect(name == expected)
    }

    @Test func theExtensionIsTakenOffAfterTheDotsAndOnce() throws {
        let name = try TitleSuggestions.fileName(from: "Name.md.\n", current: "Other", existing: [])
        #expect(name == "Name")
        let twice = try TitleSuggestions.fileName(from: "Name.md.md\n", current: "Other", existing: [])
        #expect(twice == "Name.md")
    }

    @Test func theCurrentNameIsComparedAfterNormalization() async throws {
        let env = try QuickEnv(files: ["Cafe\u{0301}.md": "Text\n"])
        await #expect(throws: QuickActionError.noChange) {
            try await runner(FakeOnDeviceModel(answer: "Caf\u{00E9}")).suggestTitle(
                request(.suggestTitle, path: "Cafe\u{0301}.md"), proposals: env.proposals)
        }
    }

    @Test func aTitleIsLimitedInBytesToo() throws {
        let emoji = String(repeating: "😀", count: 80)
        let name = try TitleSuggestions.fileName(from: emoji, current: "Other", existing: [])
        #expect(name.utf8.count <= TitleSuggestions.maxBytes)
        #expect(!name.isEmpty)
        let numbered = try TitleSuggestions.fileName(from: emoji, current: "Other", existing: [name])
        #expect(numbered.utf8.count + ".md.n62lock".utf8.count <= 255)
        #expect(numbered.hasSuffix(" 2"))
    }

    @Test func aLongTitleIsCutAtAWordAndStillValid() throws {
        let long = (1...40).map { "word\($0)" }.joined(separator: " ")
        let name = try TitleSuggestions.fileName(from: long, current: "Other", existing: [])
        #expect(name.count <= TitleSuggestions.maxLength)
        #expect(!name.hasSuffix(" "))
        let numbered = try TitleSuggestions.fileName(from: long, current: "Other", existing: [name])
        #expect(numbered.count <= TitleSuggestions.maxLength)
        #expect(numbered.hasSuffix(" 2"))
    }

    @Test func aTitleOfOnlyForbiddenCharactersIsEmpty() async throws {
        let env = try QuickEnv(files: ["Note.md": "Text\n"])
        await #expect(throws: QuickActionError.emptyAnswer) {
            try await runner(FakeOnDeviceModel(answer: "///:::***\n")).suggestTitle(
                request(.suggestTitle), proposals: env.proposals)
        }
    }

    @Test func aTitleIsOnlyForAWholeNote() async throws {
        let env = try QuickEnv(files: ["Note.md": "Text\n"])
        await #expect(throws: QuickActionError.unsupportedScope) {
            try await runner(FakeOnDeviceModel(answer: "x")).suggestTitle(
                request(.suggestTitle, .selection("Text")), proposals: env.proposals)
        }
        await #expect(throws: QuickActionError.unsupportedScope) {
            try await runner(FakeOnDeviceModel(answer: "x")).run(request(.suggestTitle), proposals: env.proposals)
        }
    }

    // MARK: Privacy and fallback

    @Test func lockedOrExcludedNotesAreNeverReadForSuggestions() async throws {
        let env = try QuickEnv(files: ["Secret/Note.md": "Text\n", "Locked.md.n62lock": "N62LOCK"])
        let store = ProposalStore(vault: env.vault, excludedFolders: ["Secret"])
        let model = FakeOnDeviceModel(answer: "x")
        let fallback = FixedProvider(text: "x")
        let sut = runner(model, fallback: fallback)
        await #expect(throws: ProposalError.notAllowed("Secret/Note.md")) {
            try await sut.suggestTitle(request(.suggestTitle, path: "Secret/Note.md"), proposals: store)
        }
        await #expect(throws: ProposalError.notAllowed("Locked.md.n62lock")) {
            try await sut.run(request(.suggestTags, path: "Locked.md.n62lock"), proposals: store)
        }
        #expect(model.requests.isEmpty)
        #expect(fallback.calls.count < 1)
    }

    @Test func withoutAModelOfTheDeviceTheProviderOfTheSettingsDoesIt() async throws {
        let env = try QuickEnv(files: ["Note.md": "Text\n"])
        let model = FakeOnDeviceModel(availability: .unavailable(.deviceNotEligible), answer: "never")
        let fallback = FixedProvider(text: "kitchen\nrecipes")

        let tags = try await runner(model, fallback: fallback).run(request(.suggestTags), proposals: env.proposals)
        let title = try await runner(model, fallback: FixedProvider(text: "Kitchen recipes")).suggestTitle(
            request(.suggestTitle), proposals: env.proposals)

        #expect(!tags.usedOnDevice)
        #expect(tags.fallback == .onDeviceUnavailable(.deviceNotEligible))
        #expect(tags.proposal.proposedText == "---\ntags: [kitchen, recipes]\n---\nText\n")
        #expect(title.name == "Kitchen recipes")
        #expect(title.fallback == .onDeviceUnavailable(.deviceNotEligible))
        #expect(model.requests.isEmpty)
    }

    @Test func withoutAnyModelTheErrorSaysWhy() async throws {
        let env = try QuickEnv(files: ["Note.md": "Text\n"])
        let model = FakeOnDeviceModel(availability: .unavailable(.modelNotReady))
        await #expect(throws: OnDeviceError.unavailable(.modelNotReady)) {
            try await runner(model).suggestTitle(request(.suggestTitle), proposals: env.proposals)
        }
        await #expect(throws: OnDeviceError.unavailable(.modelNotReady)) {
            try await runner(model).run(request(.suggestTags), proposals: env.proposals)
        }
    }

    // MARK: Tasks by guided generation

    @Test func guidedGenerationFillsTypedTasks() async throws {
        let env = try QuickEnv(files: ["Note.md": "Call Anna on Friday, buy milk.\n"])
        let model = FakeOnDeviceModel(answer: "never")
        model.tasks = [
            GeneratedTask(title: "Call Anna", due: "2026-12-18", priority: "high", tags: ["#phone", "people"]),
            GeneratedTask(title: "Buy milk", due: "", priority: "", tags: []),
        ]

        let outcome = try await runner(model).run(request(.convertToTasks), proposals: env.proposals)

        #expect(model.guidedCalls == 1)
        #expect(
            outcome.proposal.proposedText
                == "Call Anna on Friday, buy milk.\n\n- [ ] Call Anna !!! @2026-12-18 #phone #people\n- [ ] Buy milk\n")
        // The prompt is the text, never an instruction.
        #expect(model.requests[0].prompt == "Call Anna on Friday, buy milk.\n")
        #expect(!model.requests[0].instructions.contains("Call Anna"))
    }

    @Test func guidedTasksThatAreNotPlainOpenTasksAreDropped() async throws {
        let env = try QuickEnv(files: ["Note.md": "Text\n"])
        let model = FakeOnDeviceModel()
        model.tasks = [
            GeneratedTask(title: "Fine one"),
            GeneratedTask(title: "Sneaky done:2026-01-01"),
            GeneratedTask(title: "Sneaky id ^abc123"),
            GeneratedTask(title: "Two\n- [ ] injected line"),
            GeneratedTask(title: "   "),
            GeneratedTask(title: "Bad date", due: "2026-02-30", priority: "urgent", tags: ["9", "ok tag", "fine"]),
            GeneratedTask(title: "Fine one"),
            GeneratedTask(title: "- [x] Marked done by the model"),
        ]

        let outcome = try await runner(model).run(request(.convertToTasks), proposals: env.proposals)

        #expect(
            outcome.proposal.proposedText
                == "Text\n\n- [ ] Fine one\n- [ ] Two\n- [ ] Bad date #fine\n- [ ] Marked done by the model\n")
    }

    @Test func guidedTasksAreLimitedInNumberAndLength() {
        let tasks = (1...80).map { GeneratedTask(title: "Task \($0) " + String(repeating: "x", count: 500)) }
        let lines = GeneratedTasks.lines(from: tasks)
        #expect(lines.count == GeneratedTasks.maxTasks)
        for line in lines { #expect(line.count <= GeneratedTasks.maxTextLength + 6) }
    }

    @Test func guidedTasksWithNothingUsableAreNoProposal() async throws {
        let env = try QuickEnv(files: ["Note.md": "Text\n"])
        let model = FakeOnDeviceModel()
        model.tasks = [GeneratedTask(title: ""), GeneratedTask(title: "x done:2026-01-01")]
        await #expect(throws: QuickActionError.emptyAnswer) {
            try await runner(model).run(request(.convertToTasks), proposals: env.proposals)
        }
        // The model did answer: the text way is not tried after it.
        #expect(model.requests.count == 1)
    }

    @Test func aModelWithoutGuidedGenerationAnswersInTextThatIsParsedAndChecked() async throws {
        let env = try QuickEnv(files: ["Note.md": "Text\n"])
        let model = FakeOnDeviceModel(
            answer: "1. Call Anna @2026-12-18\n- [x] Buy milk done:2026-12-01\n* Pay rent ^id")

        let outcome = try await runner(model).run(request(.convertToTasks), proposals: env.proposals)

        #expect(model.guidedCalls == 1)
        #expect(outcome.proposal.proposedText == "Text\n\n- [ ] Call Anna @2026-12-18\n")
    }

    @Test func theProviderOfTheSettingsAnswersInText() async throws {
        let env = try QuickEnv(files: ["Note.md": "Text\n"])
        let model = FakeOnDeviceModel(availability: .unavailable(.appleIntelligenceNotEnabled))
        model.tasks = [GeneratedTask(title: "never")]
        let fallback = FixedProvider(text: "- [ ] Call Anna\n- [ ] Call Anna")

        let outcome = try await runner(model, fallback: fallback).run(
            request(.convertToTasks), proposals: env.proposals)

        #expect(model.guidedCalls == 0)
        #expect(outcome.proposal.proposedText == "Text\n\n- [ ] Call Anna\n")
    }

    @Test func aGuidedGenerationThatOverflowsTheContextFallsBack() async throws {
        let env = try QuickEnv(files: ["Note.md": "Text\n"])
        let model = FakeOnDeviceModel()
        model.guidedFailure = OnDeviceError.contextTooLarge

        let outcome = try await runner(model, fallback: FixedProvider(text: "- [ ] A")).run(
            request(.convertToTasks), proposals: env.proposals)

        #expect(!outcome.usedOnDevice)
        #expect(outcome.fallback == .inputTooLong(limit: 4000))
        #expect(outcome.proposal.proposedText == "Text\n\n- [ ] A\n")
    }

    @Test func aGuidedAnswerThatDoesNotDecodeFallsBackToText() async throws {
        let env = try QuickEnv(files: ["Note.md": "Text\n"])
        let model = FakeOnDeviceModel(answer: "- [ ] From text")
        model.guidedFailure = OnDeviceError.malformedAnswer

        let outcome = try await runner(model).run(request(.convertToTasks), proposals: env.proposals)

        #expect(model.guidedCalls == 1)
        #expect(outcome.usedOnDevice)
        #expect(outcome.proposal.proposedText == "Text\n\n- [ ] From text\n")
    }

    @Test func aLongTitleKeepsItsMetadataThroughTheWholeWay() async throws {
        let env = try QuickEnv(files: ["Note.md": "Text\n"])
        let title = String(repeating: "w", count: 300)
        let model = FakeOnDeviceModel()
        model.tasks = [
            GeneratedTask(title: title + " more", due: "2026-12-18", priority: "high", tags: ["alpha", "beta"]),
            GeneratedTask(title: "Short", due: "2026-12-19", priority: "low", tags: ["gamma"]),
        ]

        let outcome = try await runner(model).run(request(.convertToTasks), proposals: env.proposals)

        let expected = "Text\n\n- [ ] \(title) !!! @2026-12-18 #alpha #beta\n- [ ] Short ! @2026-12-19 #gamma\n"
        #expect(outcome.proposal.proposedText == expected)
    }

    @Test func aTextAnswerCutsOnlyTheTextOfALongTask() {
        let long = String(repeating: "w", count: 350)
        let lines = GeneratedTasks.lines(fromItems: ["\(long) !! @2026-12-18 #alpha"])
        #expect(lines == ["- [ ] \(String(repeating: "w", count: 300)) !! @2026-12-18 #alpha"])
    }

    @Test func anAddressOrAMentionInTheTitleDoesNotTakeTheDueDateAway() {
        let tasks = [
            GeneratedTask(title: "Email a@b.com", due: "2026-12-18"),
            GeneratedTask(title: "Ask @anna", due: "2026-12-19", priority: "medium"),
        ]
        let lines = GeneratedTasks.lines(from: tasks)
        #expect(lines == ["- [ ] Email a@b.com @2026-12-18", "- [ ] Ask @anna !! @2026-12-19"])
    }

    @Test func aDueDateThatTheTitleHasIsNotAddedTwice() {
        let task = GeneratedTask(
            title: "Pay rent @2026-12-20 !! #home", due: "2026-12-18", priority: "high", tags: ["Home", "bills"])
        let lines = GeneratedTasks.lines(from: [task])
        #expect(lines == ["- [ ] Pay rent @2026-12-20 !! #home #bills"])
    }

    @Test func aTaskWithManyTagsKeepsTheFirstFive() {
        let tags = (1...12).map { "tag-" + String(repeating: "x", count: 30) + "\($0)" }
        let lines = GeneratedTasks.lines(from: [GeneratedTask(title: "Do it", tags: tags)])
        #expect(lines.count == 1)
        #expect(lines[0].split(separator: " ").filter { $0.hasPrefix("#") }.count == GeneratedTasks.maxTags)
    }

    @Test func aFailureOfGuidedGenerationPropagates() async throws {
        let env = try QuickEnv(files: ["Note.md": "Text\n"])
        let model = FakeOnDeviceModel()
        model.guidedFailure = OnDeviceError.refused
        await #expect(throws: OnDeviceError.refused) {
            try await runner(model).run(request(.convertToTasks), proposals: env.proposals)
        }
    }

    @Test func everyNewActionHasInstructionsAndATarget() {
        for action in [QuickAction.suggestTags, .suggestTitle] {
            #expect(!action.instructions(targetLanguage: "English").isEmpty)
            #expect(!action.worksOnSelection)
        }
        #expect(QuickAction.suggestTags.proposesText)
        #expect(!QuickAction.suggestTitle.proposesText)
        #expect(QuickAction.fixSpelling.worksOnSelection)
    }
}
