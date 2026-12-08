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
    }
}
