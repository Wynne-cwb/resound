import Foundation

/// 录音库的文件夹组织（事实源 vault/library.json）。纯组织层，不动录音目录/契约。
/// Folders nest at most two levels: a top-level folder (no `parentId`) may hold child folders, a child
/// folder may not. Files written before nesting existed simply have no `parentId` (all top-level).
public struct LibraryFolder: Identifiable, Codable, Hashable {
    public var id: String
    public var name: String
    public var parentId: String?
    public init(id: String, name: String, parentId: String? = nil) { self.id = id; self.name = name; self.parentId = parentId }
}

public struct LibraryOrganization: Codable {
    public var folders: [LibraryFolder]
    public var assign: [String: String]   // recordingId -> folderId
    /// Written by GuGu (which data migrations it already ran). Not used here, kept as it was found.
    public var migrations: [String]?
    public init(folders: [LibraryFolder] = [], assign: [String: String] = [:], migrations: [String]? = nil) {
        self.folders = folders; self.assign = assign; self.migrations = migrations
    }
}

/// Why a folder change was refused (the app shows these as a toast).
public enum LibraryFolderError: Error, Equatable {
    case folderNotFound
    case parentNotFound
    /// The folder would end up inside itself or one of its own children.
    case cycle
    /// The result would be deeper than two levels.
    case tooDeep
}

public extension LibraryOrganization {
    /// Most levels of folders (a top-level folder and its children).
    static let maxDepth = 2

    func folder(_ id: String) -> LibraryFolder? { folders.first { $0.id == id } }
    func children(of id: String) -> [LibraryFolder] { folders.filter { $0.parentId == id } }

    /// The parent as shown: nil when the folder is top-level or its parent no longer exists.
    func effectiveParent(of f: LibraryFolder) -> String? {
        guard let p = f.parentId, p != f.id, folder(p) != nil else { return nil }
        return p
    }

    /// A folder id not in use yet (`f<ms>`, bumped while taken).
    func newFolderId(now: Date = Date()) -> String {
        var n = Int(now.timeIntervalSince1970 * 1000)
        while folders.contains(where: { $0.id == "f\(n)" }) { n += 1 }
        return "f\(n)"
    }

    /// Checks that `id` (an existing folder, or nil for a new one) may sit under `parentId`.
    func validateParent(_ parentId: String?, for id: String?) throws {
        guard let pid = parentId else { return }
        guard let parent = folder(pid) else { throw LibraryFolderError.parentNotFound }
        if let id {
            // Walk up from the new parent: meeting the folder itself means a cycle.
            var seen = Set<String>()
            var cur: LibraryFolder? = parent
            while let c = cur, seen.insert(c.id).inserted {
                if c.id == id { throw LibraryFolderError.cycle }
                cur = c.parentId.flatMap { folder($0) }
            }
        }
        // The parent's level + 1 for the folder + the folder's own subtree height must stay within two.
        let parentLevel = level(of: parent)
        let height = id.map { subtreeHeight($0) } ?? 1
        if parentLevel + height > Self.maxDepth { throw LibraryFolderError.tooDeep }
    }

    /// 1 for a top-level folder, 2 for its child, …
    func level(of f: LibraryFolder) -> Int {
        var n = 1
        var seen: Set<String> = [f.id]
        var cur = f.parentId.flatMap { folder($0) }
        while let c = cur, seen.insert(c.id).inserted { n += 1; cur = c.parentId.flatMap { folder($0) } }
        return n
    }

    /// 1 for a folder without children, 2 when it has children, …
    func subtreeHeight(_ id: String, seen: Set<String> = []) -> Int {
        guard !seen.contains(id) else { return 0 }
        let kids = children(of: id)
        return 1 + (kids.map { subtreeHeight($0.id, seen: seen.union([id])) }.max() ?? 0)
    }

    /// Top-level folders in order, each followed by its children. A folder whose parent is gone is top-level.
    func ordered() -> [LibraryFolder] {
        folders.filter { effectiveParent(of: $0) == nil }.flatMap { [$0] + children(of: $0.id) }
    }

    /// 「上级 / 名字」 for a child folder, else its name.
    func path(of f: LibraryFolder) -> String {
        effectiveParent(of: f).flatMap { folder($0) }.map { "\($0.name) / \(f.name)" } ?? f.name
    }

    /// Creates a folder, optionally under `parentId`.
    @discardableResult
    mutating func addFolder(name: String, parentId: String?, now: Date = Date()) throws -> LibraryFolder {
        try validateParent(parentId, for: nil)
        let f = LibraryFolder(id: newFolderId(now: now), name: name, parentId: parentId)
        folders.append(f)
        return f
    }

    /// Moves a folder under `parentId` (nil: top level).
    mutating func moveFolder(_ id: String, to parentId: String?) throws {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { throw LibraryFolderError.folderNotFound }
        try validateParent(parentId, for: id)
        folders[i].parentId = parentId
    }

    /// Deletes a folder. Its child folders and its recordings move up one level (to its parent, or to
    /// the top level / unfiled); nothing else is deleted. Returns false when there is no such folder.
    @discardableResult
    mutating func deleteFolder(_ id: String) -> Bool {
        guard let f = folder(id) else { return false }
        let up = effectiveParent(of: f)
        for i in folders.indices where folders[i].parentId == id { folders[i].parentId = up }
        folders.removeAll { $0.id == id }
        for (rec, fid) in assign where fid == id { assign[rec] = up }
        return true
    }
}

public enum LibraryStore {
    public static func fileURL(vaultRoot: URL) -> URL { vaultRoot.appendingPathComponent("library.json") }

    public static func load(vaultRoot: URL) -> LibraryOrganization {
        guard let d = try? Data(contentsOf: fileURL(vaultRoot: vaultRoot)),
              let org = try? JSONDecoder().decode(LibraryOrganization.self, from: d) else {
            return LibraryOrganization()
        }
        return org
    }

    public static func save(_ org: LibraryOrganization, vaultRoot: URL) throws {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: vaultRoot, withIntermediateDirectories: true)
        try enc.encode(org).write(to: fileURL(vaultRoot: vaultRoot), options: .atomic)
    }
}
