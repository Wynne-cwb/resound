import Foundation
import SwiftUI
import AppKit
import Combine
import ResoundCore

/// The live transcript while recording (2026-12-22, ported from GuGu): owns the local runtime
/// (`LiveAsrStore`, uv venv + models under `~/Library/Application Support/Resound/live-asr`), the
/// sidecars (`LiveTranscriber`) that follow the recorder, and what the UI shows (`transcript`, the
/// pill's second row, the expanded list). Nothing is saved; the normal post-meeting transcription is
/// untouched.
///
/// Settings live in UserDefaults like the other toggles (SettingsModel writes them and calls
/// `settingsChanged()`): 「录音时实时转录」 and 「英文译成中文」 (only with the former on).
@MainActor
final class LiveTranscriptController: ObservableObject {
    static let shared = LiveTranscriptController()

    nonisolated static let enabledKey = "resound.toggle.liveTranscript"
    nonisolated static let translateKey = "resound.toggle.liveTranslate"
    /// The transcript list under the pill is expanded (remembered across recordings).
    nonisolated static let expandedKey = "resound.live.expanded"

    /// The current recording's transcript (reset when a new recording starts).
    @Published private(set) var transcript = LiveTranscript()
    @Published private(set) var asrStatus = LiveAsrStore.Status(state: .missing)
    @Published private(set) var mtStatus = LiveAsrStore.Status(state: .missing)
    /// The pill's second row (nil: the pill looks exactly as without the live transcript).
    @Published private(set) var barRow: LiveBarRow?
    @Published var expanded: Bool {
        didSet { UserDefaults.standard.set(expanded, forKey: Self.expandedKey) }
    }
    /// Settings as last read (published so views follow them).
    @Published private(set) var enabled: Bool
    @Published private(set) var translate: Bool
    /// The switch in the transcript list was turned off (this recording only).
    @Published private(set) var translateOff = false
    /// English lines get their Chinese now: the setting is on, and neither the switch nor memory stopped it.
    var translating: Bool { translate && !translateOff && transcript.notice == nil }

    let store: LiveAsrStore
    private var transcriber: LiveTranscriber!
    private var recording = false
    /// The recording the transcript belongs to: late updates of an earlier one are dropped.
    private var currentStartedAt: String?
    private var statusTimer: Timer?
    private var configured = false

    private init() {
        let d = UserDefaults.standard
        store = LiveAsrStore.shared(dataDir: LiveAsrStore.defaultDataDir)
        enabled = d.bool(forKey: Self.enabledKey)
        translate = d.bool(forKey: Self.enabledKey) && d.bool(forKey: Self.translateKey)
        expanded = d.bool(forKey: Self.expandedKey)
        let store = self.store
        let memory = LiveMemoryCheck()
        transcriber = LiveTranscriber(
            // Background threads → main, in order (DispatchQueue.main is FIFO; `off` must come last).
            emit: { u in DispatchQueue.main.async { MainActor.assumeIsolated { LiveTranscriptController.shared.apply(u) } } },
            launch: { Self.launch(store) },
            mtLaunch: { Self.mtLaunch(store) },
            memoryTight: { memory.isTight(starting: $0) })
    }

    /// Called once at app start: refreshes the runtime status, prepares it when the setting is on and
    /// it is missing, and kills the sidecars when the app quits.
    func configure() {
        guard !configured else { return }
        configured = true
        refreshStatus()
        prepareIfMissing()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { LiveTranscriptController.shared.transcriber.shutdown() }
        }
    }

    // MARK: Settings

    /// The toggles changed (SettingsModel): on → prepare what is missing; off → end the live
    /// transcript of a running recording and drop a preload.
    func settingsChanged() {
        let d = UserDefaults.standard
        enabled = d.bool(forKey: Self.enabledKey)
        translate = enabled && d.bool(forKey: Self.translateKey)
        if enabled { prepareIfMissing() } else { transcriber.disable() }
        recomputeBar()
    }

    private func prepareIfMissing() {
        guard enabled else { return }
        if store.status.state == .missing || (translate && store.mtStatus.state == .missing) { prepare() }
    }

    /// Starts (or retries) preparing the runtime (and, with translation on, the translation model).
    func prepare() {
        store.prepare(translate: translate)
        refreshStatus()
        startStatusPolling()
    }

    func refreshStatus() {
        let a = store.status, m = store.mtStatus
        if a != asrStatus { asrStatus = a }
        if m != mtStatus { mtStatus = m }
        recomputeBar()
    }

    /// While something is being prepared, re-read the status twice a second (progress comes from
    /// the bytes on disk).
    private func startStatusPolling() {
        guard statusTimer == nil else { return }
        statusTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                let c = LiveTranscriptController.shared
                c.refreshStatus()
                if c.asrStatus.state != .preparing && c.mtStatus.state != .preparing {
                    c.statusTimer?.invalidate(); c.statusTimer = nil
                }
            }
        }
    }

    // MARK: Recorder

    /// RecordingController's phase changed.
    func recorderChanged(_ phase: RecordingController.Phase, startedAt: Date) {
        switch phase {
        case .idle:
            recording = false
            transcriber.recorderChanged(.idle)
        case .meetingDetected:
            recording = false
            transcriber.recorderChanged(.meetingDetected)
        case .recording:
            recording = true
            let at = ISO8601DateFormatter().string(from: startedAt)
            if currentStartedAt != at {
                currentStartedAt = at
                transcript = LiveTranscript(startedAt: at)
                translateOff = false
            }
            transcriber.recorderChanged(.recording(startedAt: at))
        case .finishing:
            recording = false
            transcriber.recorderChanged(.finishing)
        }
        recomputeBar()
    }

    /// Where the capture sends the 16 kHz mix (nil: no live transcript for this recording). Ask right
    /// after the phase went to `.recording`.
    func sink() -> (@Sendable ([Float]) -> Void)? { transcriber.sink() }

    /// The switch in the transcript list: this recording only, whatever the memory.
    func setTranslating(_ on: Bool) {
        guard recording, translate, on != translating else { return }
        if on {
            guard let l = store.mtLaunch(), transcriber.startTranslating(l) else { return }
        } else {
            transcriber.stopTranslating()
        }
        translateOff = !on
        recomputeBar()
    }

    private func apply(_ u: LiveUpdate) {
        // Late words of an earlier recording (its sidecar was still finishing) must not wipe this one.
        if let at = u.startedAt, at != currentStartedAt { return }
        transcript.apply(u)
        recomputeBar()
    }

    private func recomputeBar() {
        let row = LiveBarRow.make(recording: recording, setting: enabled, live: transcript, asr: asrStatus.state, translate: translate && !translateOff)
        if row != barRow { barRow = row }
    }

    // MARK: Launching (called by LiveTranscriber, off the main thread)

    nonisolated private static func launch(_ store: LiveAsrStore) -> LiveLaunch? {
        guard UserDefaults.standard.bool(forKey: enabledKey) else { return nil }
        // Hotwords = the canonical words of the vault glossary.
        let vault = (try? Config.load())?.vaultPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        let words = vault.map { GlossaryStore.load(vaultRoot: $0).map(\.canonical) } ?? []
        return store.launch(hotwords: words)
    }

    nonisolated private static func mtLaunch(_ store: LiveAsrStore) -> LiveLaunch? {
        let d = UserDefaults.standard
        guard d.bool(forKey: enabledKey), d.bool(forKey: translateKey) else { return nil }
        return store.mtLaunch()
    }
}
