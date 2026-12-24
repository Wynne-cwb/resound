import Foundation

/// What the running app is doing right now, for `scripts/install-app.sh`: replacing the app means quitting it,
/// which would cut a recording short or drop a transcription half way. The app rewrites
/// `~/Library/Application Support/Resound/busy.json` on every change, before the work starts. The file stays after
/// a crash or quit, so a reader must compare `pid` with the running process.
public struct BusyState: Codable, Equatable {
    public var pid: Int32
    public var recording: Bool     // recording, or finishing the audio file
    public var processing: Int     // transcriptions, merges, speaker identifications, summaries waiting or running
    public init(pid: Int32 = ProcessInfo.processInfo.processIdentifier, recording: Bool = false, processing: Int = 0) {
        self.pid = pid; self.recording = recording; self.processing = processing
    }

    public static func fileURL(dataDir: URL = LiveAsrStore.defaultDataDir) -> URL { dataDir.appendingPathComponent("busy.json") }

    public func write(dataDir: URL = LiveAsrStore.defaultDataDir) throws {
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        try enc.encode(self).write(to: Self.fileURL(dataDir: dataDir), options: .atomic)
    }
}
