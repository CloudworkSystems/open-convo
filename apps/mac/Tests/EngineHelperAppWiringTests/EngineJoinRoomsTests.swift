import DeskHost
import DeskWindowKit
import EngineHelperClient
import Foundation
import Testing
import TrueConvoIdentity
@testable import EngineHelperAppWiring

@Suite("EngineJoin Rooms wiring (True Convo Test only)")
struct EngineJoinRoomsTests {
    @Test("Real shipping app gets nil from EngineJoin.make even when EngineHelperRoomsDir is set")
    @MainActor
    func realAppNeverEnablesRoomsWiring() throws {
        let suite = "com.trueconvo.test.enginejoin-rooms-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("/tmp/invented-rooms", forKey: EngineJoin.SettingsKey.roomsDir)

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ej-real-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let paths = DeskPaths(applicationSupport: base)
        let joined = EngineJoin.make(
            for: .release,
            paths: paths,
            executable: URL(fileURLWithPath: "/usr/bin/true"),
            defaults: defaults,
            localRoomBridge: nil,
            log: { _, _ in }
        )
        #expect(joined == nil)
    }

    @Test("EngineJoin.settings parses EngineHelperRoomsDir and includes it in requiredProtectedStorePaths")
    func parsesRoomsDirAndProtectsItInSBPL() throws {
        let suite = "com.trueconvo.test.enginejoin-rooms-settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("/usr/local/bin/node", forKey: EngineJoin.SettingsKey.node)
        defaults.set("/Users/invented/engine/main.js", forKey: EngineJoin.SettingsKey.helper)
        defaults.set("/Users/invented/test-logbook.db", forKey: EngineJoin.SettingsKey.logbook)
        defaults.set("/Users/invented/test-vault", forKey: EngineJoin.SettingsKey.vault)
        defaults.set("/Users/invented/test-memory.db", forKey: EngineJoin.SettingsKey.memoryDb)
        defaults.set("/Users/invented/test-decisions", forKey: EngineJoin.SettingsKey.decisionsDir)
        defaults.set("/Users/invented/test-decisions-store.json", forKey: EngineJoin.SettingsKey.decisionsStore)
        defaults.set("/Users/invented/test-snapshots", forKey: EngineJoin.SettingsKey.snapshotsDir)
        defaults.set("/Users/invented/test-rooms", forKey: EngineJoin.SettingsKey.roomsDir)

        let parsed = EngineJoin.settings(from: defaults)
        #expect(parsed.rooms?.roomsDir == "/Users/invented/test-rooms")
        #expect(parsed.rooms?.keysMode == .testKeychain)
        #expect(EngineJoin.requiredProtectedStorePaths(for: parsed).contains("/Users/invented/test-rooms"))
        #expect(EngineJoin.logName(.roomsSettingsRefused("bad")) == "rooms-settings-refused")
    }
}
