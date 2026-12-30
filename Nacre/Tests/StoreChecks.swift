import XCTest
@testable import Nacre

final class StoreChecks: XCTestCase {
    @MainActor
    func testStorePersistenceAndArchiveChecks() throws {
        let suite = "nacre.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = StudioStore(defaults: defaults)
        XCTAssertTrue(store.profiles.isEmpty)
        store.settings.clockEnabled = true
        store.settings.clockStyle = .monospaced
        store.saveProfile(name: "  Night  ")
        XCTAssertEqual(store.profiles.count, 1)
        XCTAssertEqual(store.profiles[0].name, "Night")
        let snapshot = store.profiles[0]
        store.reset()
        XCTAssertFalse(store.settings.clockEnabled)
        store.restore(snapshot)
        XCTAssertTrue(store.settings.clockEnabled)
        XCTAssertEqual(store.settings.clockStyle, .monospaced)
        let reopened = StudioStore(defaults: defaults)
        XCTAssertEqual(reopened.settings, store.settings)
        XCTAssertEqual(reopened.profiles, store.profiles)
        XCTAssertNil(reopened.applied)
        let archive = try store.exportArchive()
        reopened.reset()
        try reopened.importArchive(archive)
        XCTAssertEqual(reopened.settings, store.settings)
        XCTAssertEqual(reopened.profiles.count, 1)
        XCTAssertNil(reopened.applied)
        let previous = reopened.settings
        XCTAssertThrowsError(try reopened.importArchive(Data("{\"version\":99}".utf8)))
        XCTAssertEqual(reopened.settings, previous)
        var invalid = TweakSettings()
        invalid.bounce = 3
        invalid.glowStrength = -.infinity
        XCTAssertEqual(invalid.validated().bounce, 1)
        XCTAssertEqual(invalid.validated().glowStrength, 0.5)
    }
}
