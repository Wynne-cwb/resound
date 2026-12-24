import XCTest
@testable import ResoundCore

/// Nested folders (two levels at most), and what library.json keeps on save.
final class LibraryFoldersTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lf-\(UUID().uuidString.prefix(8))")
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func org(_ folders: [LibraryFolder], assign: [String: String] = [:]) -> LibraryOrganization {
        LibraryOrganization(folders: folders, assign: assign, migrations: nil)
    }

    func testOldFileWithoutParentsStillLoads() throws {
        let json = #"{"folders":[{"id":"a","name":"产品"}],"assign":{"r1":"a"}}"#
        try json.write(to: LibraryStore.fileURL(vaultRoot: root), atomically: true, encoding: .utf8)
        let o = LibraryStore.load(vaultRoot: root)
        XCTAssertEqual(o.folders, [LibraryFolder(id: "a", name: "产品")])
        XCTAssertNil(o.folders[0].parentId)
        XCTAssertNil(o.migrations, "an old file has no migrations recorded")
        XCTAssertEqual(o.assign["r1"], "a")
    }

    func testParentValidation() throws {
        var o = org([LibraryFolder(id: "top", name: "1 on 1"), LibraryFolder(id: "kid", name: "Jerry", parentId: "top"),
                     LibraryFolder(id: "other", name: "需求")])
        // a new folder: under a top-level folder yes, under a child no, under a missing one no
        let made = try o.addFolder(name: "Sara", parentId: "top")
        XCTAssertEqual(made.parentId, "top")
        XCTAssertThrowsError(try o.addFolder(name: "x", parentId: "kid")) { XCTAssertEqual($0 as? LibraryFolderError, .tooDeep) }
        XCTAssertThrowsError(try o.addFolder(name: "x", parentId: "nope")) { XCTAssertEqual($0 as? LibraryFolderError, .parentNotFound) }
        // moves: into itself / its own child is a cycle; a folder with children cannot go under another
        XCTAssertThrowsError(try o.moveFolder("top", to: "top")) { XCTAssertEqual($0 as? LibraryFolderError, .cycle) }
        XCTAssertThrowsError(try o.moveFolder("top", to: "kid")) { XCTAssertEqual($0 as? LibraryFolderError, .cycle) }
        XCTAssertThrowsError(try o.moveFolder("top", to: "other")) { XCTAssertEqual($0 as? LibraryFolderError, .tooDeep) }
        XCTAssertThrowsError(try o.moveFolder("other", to: "kid")) { XCTAssertEqual($0 as? LibraryFolderError, .tooDeep) }
        XCTAssertThrowsError(try o.moveFolder("nope", to: nil)) { XCTAssertEqual($0 as? LibraryFolderError, .folderNotFound) }
        try o.moveFolder("other", to: "top")
        XCTAssertEqual(o.folder("other")?.parentId, "top")
        try o.moveFolder("kid", to: nil)
        XCTAssertNil(o.folder("kid")?.parentId)
        // ids never collide, even within one millisecond
        let now = Date(timeIntervalSince1970: 1)
        o.folders.append(LibraryFolder(id: "f1000", name: "taken"))
        XCTAssertEqual(o.newFolderId(now: now), "f1001")
    }

    func testDeleteMovesChildrenAndRecordingsUpOneLevel() {
        var o = org([LibraryFolder(id: "top", name: "1 on 1"), LibraryFolder(id: "kid", name: "Jerry", parentId: "top"),
                     LibraryFolder(id: "kid2", name: "Ben", parentId: "top")],
                    assign: ["r1": "top", "r2": "kid", "r3": "kid2"])
        XCTAssertTrue(o.deleteFolder("kid"))
        XCTAssertEqual(o.assign["r2"], "top", "a child's recordings go to its parent")
        XCTAssertTrue(o.deleteFolder("top"))
        XCTAssertEqual(o.folders.map(\.id), ["kid2"])
        XCTAssertNil(o.folders[0].parentId, "children become top-level")
        XCTAssertNil(o.assign["r1"], "a top-level folder's recordings become unfiled")
        XCTAssertNil(o.assign["r2"])
        XCTAssertEqual(o.assign["r3"], "kid2")
        XCTAssertFalse(o.deleteFolder("top"))
    }

    func testSavingKeepsParentsAndUnknownMigrations() throws {
        var o = org([LibraryFolder(id: "top", name: "1 on 1"), LibraryFolder(id: "kid", name: "Jerry", parentId: "top")], assign: ["r1": "kid"])
        o.migrations = ["one-on-one-parent"]
        try LibraryStore.save(o, vaultRoot: root)
        let back = LibraryStore.load(vaultRoot: root)
        XCTAssertEqual(back.folders, o.folders)
        XCTAssertEqual(back.assign, o.assign)
        XCTAssertEqual(back.migrations, ["one-on-one-parent"])
    }

    func testOrderedPutsChildrenAfterTheirParent() {
        let o = org([LibraryFolder(id: "kid", name: "Jerry", parentId: "top"), LibraryFolder(id: "a", name: "需求"),
                     LibraryFolder(id: "top", name: "1 on 1"), LibraryFolder(id: "lost", name: "孤儿", parentId: "gone")])
        XCTAssertEqual(o.ordered().map(\.id), ["a", "top", "kid", "lost"])
        XCTAssertEqual(o.ordered().map { o.path(of: $0) }, ["需求", "1 on 1", "1 on 1 / Jerry", "孤儿"])
    }
}
