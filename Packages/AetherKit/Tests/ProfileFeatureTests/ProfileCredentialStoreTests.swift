import XCTest
@testable import ProfileFeature

final class ProfileCredentialStoreTests: XCTestCase {
    func testIndependentPlaintextFilesReopenClearAndPermissions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ProfileCredentials-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ProfileCredentialStore(directory: directory)
        XCTAssertEqual(try store.load(.assistant), "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        try store.save("synthetic-assistant", for: .assistant)
        try store.save("synthetic-autofill", for: .autofill)
        let reopened = ProfileCredentialStore(directory: directory)
        XCTAssertTrue(try reopened.load(.assistant) == "synthetic-assistant")
        XCTAssertTrue(try reopened.load(.autofill) == "synthetic-autofill")
        XCTAssertTrue(try Data(contentsOf: store.file(for: .assistant)) == Data("synthetic-assistant".utf8))
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: store.file(for: .assistant).path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        try store.save("", for: .assistant)
        XCTAssertEqual(try reopened.load(.assistant), "")
        XCTAssertTrue(try reopened.load(.autofill) == "synthetic-autofill")
    }
    func testUnreadableDataAndFailedSaveDoNotReplaceOtherCredentials() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ProfileCredentials-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ProfileCredentialStore(directory: directory)
        try store.save("synthetic-original", for: .assistant)
        try Data([0xff, 0xfe]).write(to: store.file(for: .autofill))
        XCTAssertThrowsError(try store.load(.autofill))
        try FileManager.default.removeItem(at: store.file(for: .autofill))
        try FileManager.default.createDirectory(at: store.file(for: .autofill), withIntermediateDirectories: false)
        XCTAssertThrowsError(try store.save("synthetic-new", for: .autofill))
        XCTAssertTrue(try store.load(.assistant) == "synthetic-original")
    }
}
