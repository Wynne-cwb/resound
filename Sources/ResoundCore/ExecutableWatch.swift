import Foundation

/// Notices that this process's own executable was replaced on disk, i.e. the app was updated.
///
/// `resound-cli mcp serve` lives as long as the agent session that started it. After an update it keeps
/// running from the deleted file, macOS can no longer tell which program it is, and denies it the
/// Documents folder where the vault usually lives. Worse, that denial sticks to the whole agent session:
/// a freshly started server in the same session is denied too, until the session's own process restarts
/// (reproduced 2026-12-31). So once the file is gone, this process must not touch the vault even once.
struct ExecutableWatch: Sendable {
    private struct FileID: Equatable { let device: dev_t; let inode: ino_t }

    let path: String
    private let original: FileID

    init?(path: String? = Bundle.main.executablePath) {
        guard let path, let id = Self.fileID(path) else { return nil }
        self.path = path
        self.original = id
    }

    /// False while the path is missing: the installer is between moving the old app away and moving the
    /// new one in, and a client that restarts the server right then would find nothing to start.
    var wasReplaced: Bool {
        guard let now = Self.fileID(path) else { return false }
        return now != original
    }

    /// True when the original file is no longer at its path, whether or not a new one is there yet.
    var isGone: Bool { Self.fileID(path) != original }

    private static func fileID(_ path: String) -> FileID? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return FileID(device: st.st_dev, inode: st.st_ino)
    }
}

/// Counts running tool calls, so the server never exits in the middle of one or before its reply is out.
actor CallActivity {
    private var running = 0
    private var lastEnd = Date.distantPast

    func begin() { running += 1 }
    func end() { running -= 1; lastEnd = Date() }
    func isIdle(for seconds: TimeInterval) -> Bool {
        running == 0 && Date().timeIntervalSince(lastEnd) >= seconds
    }
}
