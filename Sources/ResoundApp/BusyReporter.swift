import Foundation
import ResoundCore

/// Keeps `busy.json` current (see `BusyState`). Each source reports its own part; the file is written only when
/// the total changes, and synchronously, so it is on disk before the reported work begins.
@MainActor
final class BusyReporter {
    static let shared = BusyReporter()
    private var state = BusyState()

    func start() { write() }
    func setRecording(_ on: Bool) { update { $0.recording = on } }
    func setProcessing(_ n: Int) { update { $0.processing = n } }

    private func update(_ change: (inout BusyState) -> Void) {
        var next = state
        change(&next)
        guard next != state else { return }
        state = next
        write()
    }
    private func write() {
        do { try state.write() } catch { AppLog.error("busy-state", error) }
    }
}
