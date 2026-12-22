import XCTest
@testable import Arrowclip

final class EarlierVersionTests: XCTestCase {
    private var root: URL!
    private var old: URL { root.appendingPathComponent("Old") }
    private var new: URL { root.appendingPathComponent("New") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("arrowclip-tests-\(UUID().uuidString)")
        try write("old", "Old/Recordings/one/recording.mp4")
        try write("old", "Old/config.json")
        try write("old", "Old/chalk.log")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func write(_ text: String, _ path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testMovesEverythingOnFirstLaunch() {
        XCTAssertEqual(EarlierVersion.move(from: old, to: new), [])
        XCTAssertEqual(read("New/Recordings/one/recording.mp4"), "old")
        XCTAssertEqual(read("New/config.json"), "old")
        XCTAssertEqual(read("New/arrowclip.log"), "old")
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertEqual(EarlierVersion.move(from: old, to: new), [])
    }

    func testMergeKeepsNewerFilesAndLosesNothing() throws {
        try write("new", "New/config.json")
        try write("new", "New/Recordings/two/recording.mp4")
        XCTAssertEqual(EarlierVersion.move(from: old, to: new), [])
        XCTAssertEqual(read("New/Recordings/one/recording.mp4"), "old")
        XCTAssertEqual(read("New/Recordings/two/recording.mp4"), "new")
        XCTAssertEqual(read("New/config.json"), "new")
        XCTAssertEqual(read("Old/config.json"), "old")
    }

    func testDefaultsAreAdoptedOnce() throws {
        let name = "arrowclip-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("new", forKey: "both")
        EarlierVersion.adoptDefaults(from: ["both": "old", "only": "old"], to: defaults)
        XCTAssertEqual(defaults.string(forKey: "both"), "new")
        XCTAssertEqual(defaults.string(forKey: "only"), "old")
        defaults.removeObject(forKey: "only")
        EarlierVersion.adoptDefaults(from: ["only": "old"], to: defaults)
        XCTAssertNil(defaults.string(forKey: "only"))
    }
}
