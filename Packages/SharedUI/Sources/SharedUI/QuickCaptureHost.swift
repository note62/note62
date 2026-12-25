import Observation

/// The quick capture of one window of the iPhone and the iPad: its models and the pickers over it. It lives as long
/// as the window, not as long as the column whose "+" was tapped: the columns are rebuilt (a keyboard shortcut in a
/// narrow window, another tab), and a running recording, a typed text or a scan must keep its sheet.
@MainActor @Observable
public final class QuickCaptureHost {
    /// The models of the quick capture for one open vault.
    public struct Station {
        public let session: VaultSession
        public let text: QuickCaptureModel
        public let voice: VoiceNoteModel
    }

    public typealias Factory = @MainActor (VaultSession) -> (QuickCaptureModel, VoiceNoteModel)

    public private(set) var station: Station?
    public var isChoosingPhoto = false
    public var isTakingPhoto = false
    public var isScanning = false

    @ObservationIgnored private let make: Factory

    public init(make: @escaping Factory) {
        self.make = make
    }

    /// Whether something the person has started is still open.
    public var isInProgress: Bool {
        if isChoosingPhoto || isTakingPhoto || isScanning { return true }
        guard let station else { return false }
        return station.voice.state != .idle || station.text.textKind != nil || station.text.failure != nil
            || station.text.pendingScan != nil
    }

    /// Opens the next stored draft (``QuickCaptureModel/restoreDraft()``), but never over something else of the
    /// capture. Returns `false` when it is to be tried again.
    public func restoreDraftWhenIdle() async -> Bool {
        guard let station, !isInProgress else { return false }
        return await station.text.restoreDraft()
    }

    /// What a scan that waits for its question depends on (``KeptScans``): after a change it is worth asking again.
    public struct ScanReadiness: Equatable {
        let station: ObjectIdentifier?
        let isBusy: Bool
        let isAsking: Bool
    }

    public var scanReadiness: ScanReadiness {
        ScanReadiness(
            station: station.map { ObjectIdentifier($0.session) }, isBusy: isInProgress,
            isAsking: station?.text.pendingScan != nil)
    }

    /// The station of `session`. Work in progress keeps the one it was started in, so what is recorded or typed goes
    /// to its own vault also after another one was opened in the window.
    @discardableResult
    public func station(for session: VaultSession) -> Station {
        if let station, station.session === session || isInProgress { return station }
        let (text, voice) = make(session)
        let new = Station(session: session, text: text, voice: voice)
        station = new
        return new
    }

    /// The vault of the window was closed: the models go, unless there is work in progress.
    public func release() {
        if !isInProgress { station = nil }
    }
}
