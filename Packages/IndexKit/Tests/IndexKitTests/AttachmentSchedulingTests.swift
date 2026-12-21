import Foundation
import Testing

@testable import IndexKit

/// When and how the text of attachments is read next to the vectors of the notes (#892): at a priority that gets
/// the processor on a busy machine, with the models of the extractor loaded while the notes are embedded, and
/// never in the way of a note that changes meanwhile.
@Suite struct AttachmentSchedulingTests {
    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer

    init() async throws {
        env = try TestVault()
        try env.write("Obrazky.md", "# Obrázky\n\n![[a.png]] ![[b.png]] ![[c.png]]\n")
        for number in 0..<40 {
            try env.write("Kolo \(number).md", "# Kolo \(number)\n\nServis kola, řetěz a brzdy číslo \(number).\n")
        }
        for name in ["a", "b", "c"] { try env.writeData("attachments/\(name).png", Data([1, 2, 3])) }
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
        try await indexer.sync()
    }

    /// How long the fakes wait for the test at most: only a test that failed waits that long.
    static let holdLimit: TimeInterval = 300

    /// The models are prepared once per process (`AttachmentModelWarmup.shared`, #907): each test has its own.
    static func ownWarmup() -> IndexEnricher.Configuration {
        var configuration = IndexEnricher.Configuration()
        configuration.modelWarmup = AttachmentModelWarmup()
        return configuration
    }

    @Test func attachmentsAreReadAtThePriorityOfTheVectors() async throws {
        let log = EventLog()
        let extractor = LoggingExtractor(log: log)
        try await IndexEnricher(
            vault: env.vault, index: index, embedder: nil, extractor: extractor, configuration: Self.ownWarmup()
        ).run()
        // `utility` got almost no processor on a busy machine: the first image waited minutes.
        #expect(extractor.priorities == [.userInitiated, .userInitiated, .userInitiated])
        // `prepare` runs on a thread of its own, nobody waits for it.
        let started = Date()
        while extractor.preparePriority == nil {
            try #require(Date().timeIntervalSince(started) < Self.holdLimit, "The models were never prepared.")
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(extractor.preparePriority == .userInitiated)
    }

    @Test func theModelsOfTheExtractorAreLoadedWhileTheNotesAreEmbedded() async throws {
        let log = EventLog()
        let embedder = LoggingEmbedder(log: log, delay: 0.02)
        let extractor = LoggingExtractor(log: log)
        var configuration = Self.ownWarmup()
        configuration.embeddingBatchSize = 8
        try await IndexEnricher(
            vault: env.vault, index: index, embedder: embedder, extractor: extractor, configuration: configuration
        ).run()
        let events = log.events
        let prepare = try #require(events.firstIndex(of: "prepare"))
        let lastEmbedding = try #require(events.lastIndex { $0.hasPrefix("embed") })
        #expect(prepare < lastEmbedding)
        #expect(events.filter { $0 == "prepare" }.count == 1)
    }

    @Test func aVaultWithoutAttachmentsDoesNotLoadTheModels() async throws {
        try env.write("Obrazky.md", "# Obrázky\n\nUž bez obrázků.\n")
        try await indexer.sync()
        let log = EventLog()
        try await IndexEnricher(
            vault: env.vault, index: index, embedder: nil, extractor: LoggingExtractor(log: log),
            configuration: Self.ownWarmup()
        ).run()
        #expect(log.events.isEmpty)
    }

    @Test func aNoteThatChangesWhileAttachmentsAreReadIsEmbeddedBeforeTheRest() async throws {
        let log = EventLog()
        let embedder = LoggingEmbedder(log: log, delay: 0)
        let extractor = LoggingExtractor(log: log, holding: "a.png")
        let enricher = IndexEnricher(vault: env.vault, index: index, embedder: embedder, extractor: extractor)
        let run = Task { try await enricher.run() }
        // The first file is being read: a note changes meanwhile. The test waits for that state however long the notes
        // take to embed: a run that gave up after a while (on a busy machine) changed the note before the first file,
        // and the note was rightly embedded before it (#1083).
        let started = Date()
        while !log.events.contains("read a.png") {
            try #require(Date().timeIntervalSince(started) < Self.holdLimit, "The first file was never read.")
            try await Task.sleep(for: .milliseconds(10))
        }
        try env.write("Nova.md", "# Nová\n\nZahrada a rajčata.\n")
        try await indexer.apply([.changed("Nova.md")])
        extractor.release()
        try await run.value
        let events = log.events
        let newNote = try #require(events.firstIndex { $0.hasPrefix("embed") && $0.contains("Zahrada") })
        let lastFile = try #require(events.firstIndex(of: "read c.png"))
        #expect(events.firstIndex(of: "read a.png")! < newNote)
        #expect(newNote < lastFile)
        #expect(try await index.scalar("SELECT count(*) FROM attachment_text WHERE source = 'ocr'") == 3)
        #expect(try await index.enrichmentBacklog().isEmpty)
    }
}

/// What the fakes did, in order.
final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []

    func add(_ event: String) { lock.withLock { list.append(event) } }
    var events: [String] { lock.withLock { list } }
}

/// Logs each chunk it embeds; `delay` makes each call take that long.
final class LoggingEmbedder: TextEmbedder, @unchecked Sendable {
    let modelID = "fake.logging"
    let dimension = 32
    private let log: EventLog
    private let delay: TimeInterval
    private let fake = FakeEmbedder()

    init(log: EventLog, delay: TimeInterval) {
        self.log = log
        self.delay = delay
    }

    func embed(_ text: String) throws -> [Float] {
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        log.add("embed \(text)")
        return try fake.embed(text)
    }
}

/// The model is prepared once for the life of the warmup (once per launch for `shared`, #907), also when many ask
/// at the same time, and everyone who asked hears when it is done.
@Suite struct AttachmentModelWarmupTests {
    @Test(.timeLimit(.minutes(1)))
    func theModelIsPreparedOnceAndEveryoneHearsWhenItIsDone() async throws {
        let log = EventLog()
        let extractor = LoggingExtractor(log: log)
        let warmup = AttachmentModelWarmup()
        #expect(warmup.current == .idle)
        let done = EventLog()
        let started = (0..<8).map { number in
            warmup.start(extractor, qos: .utility) { done.add("done \(number)") }
        }
        #expect(started.filter { $0 }.count == 1)
        // Until everyone heard; the time limit of the test ends a wait that never does.
        while done.events.count < 8 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(done.events.count == 8)
        #expect(warmup.current == .done)
        #expect(extractor.preparePriority == .utility)
        // Asked again later: nothing runs, the answer comes at once.
        #expect(!warmup.start(extractor) { done.add("late") })
        #expect(done.events.last == "late")
        #expect(log.events.filter { $0 == "prepare" }.count == 1)
    }
}

/// Logs `prepare` and each file it reads with the priority of the thread; holds the read of the file `holding`
/// until ``release()``.
final class LoggingExtractor: AttachmentTextExtractor, @unchecked Sendable {
    private let log: EventLog
    private let holding: String?
    private let gate = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var seen: [QualityOfService] = []
    private var prepared: QualityOfService?

    init(log: EventLog, holding: String? = nil) {
        self.log = log
        self.holding = holding
    }

    var priorities: [QualityOfService] { lock.withLock { seen } }
    var preparePriority: QualityOfService? { lock.withLock { prepared } }

    func release() { gate.signal() }

    func prepare() {
        lock.withLock { prepared = Thread.current.qualityOfService }
        log.add("prepare")
    }

    func extractText(from url: URL, kind: String, control: ExtractionControl) throws -> ExtractedText? {
        lock.withLock { seen.append(Thread.current.qualityOfService) }
        log.add("read \(url.lastPathComponent)")
        // Held until the test releases it: a short limit let the other files be read before the note that changed.
        if url.lastPathComponent == holding {
            _ = gate.wait(timeout: .now() + AttachmentSchedulingTests.holdLimit)
        }
        return ExtractedText(source: "ocr", text: "text \(url.lastPathComponent)")
    }
}
