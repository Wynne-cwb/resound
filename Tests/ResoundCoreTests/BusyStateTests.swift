import XCTest
@testable import ResoundCore

/// `scripts/install-app.sh` reads this file by field name; renaming a field would make it refuse every install.
final class BusyStateTests: XCTestCase {
    func testFileHasTheFieldsTheInstallerReads() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("busy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try BusyState(pid: 42, recording: true, processing: 3).write(dataDir: dir)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("busy.json"))) as? [String: Any])
        XCTAssertEqual(json["pid"] as? Int, 42)
        XCTAssertEqual(json["recording"] as? Bool, true)
        XCTAssertEqual(json["processing"] as? Int, 3)
    }
}
