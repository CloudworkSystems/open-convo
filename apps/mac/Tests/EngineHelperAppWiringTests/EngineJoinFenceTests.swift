import DeskWindowKit
@testable import EngineHelperAppWiring
import EngineHelperClient
import Foundation
import Testing
import TrueConvoIdentity

@Suite("EngineJoin Contract v3 fence wiring (True Convo Test only)")
struct EngineJoinFenceTests {
    @Test("EngineJoin parses Contract v3 fence settings in Test mode and stays nil for the real app")
    func engineJoinFenceSettingsAndIdentityGate() throws {
        let suiteName = "EngineJoinFenceTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("/opt/homebrew/bin/node", forKey: EngineJoin.SettingsKey.node)
        defaults.set("/tmp/invented/main.js", forKey: EngineJoin.SettingsKey.helper)
        defaults.set("/tmp/invented/trace.db", forKey: EngineJoin.SettingsKey.logbook)
        defaults.set("/tmp/invented/vault", forKey: EngineJoin.SettingsKey.vault)
        defaults.set("/tmp/invented/memory.db", forKey: EngineJoin.SettingsKey.memoryDb)
        defaults.set("/tmp/invented/decisions", forKey: EngineJoin.SettingsKey.decisionsDir)
        defaults.set("/tmp/invented/decisions-state/head.json", forKey: EngineJoin.SettingsKey.decisionsStore)
        defaults.set("/tmp/invented/snapshots", forKey: EngineJoin.SettingsKey.snapshotsDir)
        defaults.set("/tmp/invented/tool-home", forKey: EngineJoin.SettingsKey.toolHome)

        let parsed = EngineJoin.settings(from: defaults)
        #expect(parsed.fence?.decisionsDir == "/tmp/invented/decisions")
        #expect(parsed.fence?.decisionsStorePath == "/tmp/invented/decisions-state/head.json")
        #expect(parsed.fence?.snapshotsDir == "/tmp/invented/snapshots")
        #expect(parsed.fence?.toolHome == "/tmp/invented/tool-home")
        #expect(parsed.fence?.keysMode == .testKeychain)

        // Real app identity MUST still get nil (completely untouched)
        #expect(!EngineJoin.turnsOn(for: .release))
        #expect(EngineJoin.turnsOn(for: .test))
        #expect(EngineJoin.logName(.fenceSettingsRefused("refused")) == "fence-settings-refused")

        // F1 + F4: requiredProtectedStorePaths covers all helper stores & WAL/SHM/journal sidecars,
        // and expectedFenceCode derives `<repo>/tools/fence` from EngineHelperScript.
        let required = Set(EngineJoin.requiredProtectedStorePaths(for: parsed))
        for expected in [
            "/tmp/invented/trace.db",
            "/tmp/invented/trace.db-wal",
            "/tmp/invented/trace.db-shm",
            "/tmp/invented/vault",
            "/tmp/invented/memory.db",
            "/tmp/invented/memory.db-wal",
            "/tmp/invented/memory.db-shm",
            "/tmp/invented/decisions",
            "/tmp/invented/decisions-state/head.json",
            "/tmp/invented/decisions-state/head.json.journal.json",
            "/tmp/invented/snapshots",
        ] {
            #expect(required.contains(expected), "missing required protected store \(expected)")
        }
        #expect(EngineJoin.expectedFenceCode(for: "/opt/invented/CONVO-CORE/tca/bridge/dist/helper/main.js") == "/opt/invented/CONVO-CORE/tools/fence")
    }

    @Test("Round 2 P2 regression: EngineJoin wires controls.onRunning so Retry triggers fence maintenance")
    @MainActor
    func engineJoinWiresOnRunningForRetry() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("engine-join-retry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName = "EngineJoinRetryTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let connection = EngineHelperConnection(
            currentSettings: { EngineJoin.settings(from: defaults) },
            supervisorPath: "/opt/invented/ParticipantSupervisor",
            workParent: root
        )
        let join = EngineJoin(connection: connection,
                              currentSettings: { EngineJoin.settings(from: defaults) },
                              supervisorPath: "/opt/invented/ParticipantSupervisor",
                              workParent: root,
                              log: { _, _ in })
        #expect(join.controls.onRunning != nil, "EngineJoin must hook controls.onRunning so Retry triggers fence maintenance")
    }
}
