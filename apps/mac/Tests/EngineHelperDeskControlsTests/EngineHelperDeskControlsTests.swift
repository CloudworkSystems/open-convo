import DeskWindowKit
import EngineHelperClient
@testable import EngineHelperDeskControls
import Foundation
import Testing

// The engine helper behind the status line, against the real connection.
// These cases need no helper process: the settings refuse before any start.
// The live path (a fake helper under the real supervisor) is covered by
// EngineHelperClientTests; the line's own drawing by DeskWindowKitTests.

@MainActor
@Suite("Engine helper behind the Desk window's status line")
struct EngineHelperDeskControlsTests {
    func connection(node: String, helper: String, logbook: String) -> EngineHelperConnection {
        EngineHelperConnection(settings: EngineHelperSettings(nodePath: node, helperPath: helper, logbookPath: logbook),
                               supervisorPath: "/invented/supervisor",
                               workParent: FileManager.default.temporaryDirectory, timeout: .seconds(1),
                               realLogbook: "/invented/not-the-real/trace.db")
    }

    @Test("Every connection status maps to one window state")
    func mapping() {
        typealias C = EngineHelperDeskControls
        #expect(C.state(.notStarted) == .notStarted)
        #expect(C.state(.notSet) == .notSet)
        #expect(C.state(.notFound(path: "/invented/node")) == .notFound(path: "/invented/node"))
        #expect(C.state(.starting) == .starting)
        #expect(C.state(.running(version: "0.1.0")) == .running(version: "0.1.0"))
        #expect(C.state(.versionMismatch(seen: 2)) == .versionMismatch(seen: 2, expected: 1))
        #expect(C.state(.stopped) == .stopped)
    }

    @Test("Nothing starts until start() or Retry; an empty logbook setting shows 'set a test logbook'")
    func notSet() async {
        let controls = EngineHelperDeskControls(connection: connection(node: "/bin/sh", helper: "/invented/helper.js", logbook: ""))
        var changes = 0
        controls.onChange = { changes += 1 }
        #expect(controls.state == .notStarted)
        await controls.start()
        #expect(controls.state == .notSet)
        #expect(DeskEngineStatusWording.line(controls.state) == "Engine: not started, set a test logbook")
        #expect(changes >= 1)
    }

    @Test("A missing Node shows 'not found' with the path tried; Retry tries once more and says the same")
    func notFoundThenRetry() async {
        let controls = EngineHelperDeskControls(connection: connection(node: "/invented/no/node", helper: "/invented/helper.js",
                                                                       logbook: "/invented/test/trace.db"))
        await controls.start()
        #expect(controls.state == .notFound(path: "/invented/no/node"))
        var sawRetrying = false
        controls.onChange = { if controls.isRetrying { sawRetrying = true } }
        await controls.retry()
        #expect(sawRetrying, "the line can disable Retry while one is under way")
        #expect(!controls.isRetrying)
        #expect(controls.state == .notFound(path: "/invented/no/node"))
    }

    @Test("Retry reads the settings again: a corrected setting is used without rebuilding anything")
    func retryReadsCorrectedSettings() async {
        let box = SettingsBox(EngineHelperSettings(nodePath: "/bin/sh", helperPath: "/invented/helper.js", logbookPath: ""))
        let live = EngineHelperConnection(currentSettings: { box.value }, supervisorPath: "/invented/supervisor",
                                          workParent: FileManager.default.temporaryDirectory, timeout: .seconds(1),
                                          realLogbook: "/invented/not-the-real/trace.db")
        let controls = EngineHelperDeskControls(connection: live)
        await controls.start()
        #expect(controls.state == .notSet)
        // The owner sets a test logbook; the helper path is still wrong.
        box.value = EngineHelperSettings(nodePath: "/bin/sh", helperPath: "/invented/no/helper.js", logbookPath: "/invented/test/trace.db")
        await controls.retry()
        #expect(controls.state == .notFound(path: "/invented/no/helper.js"), "the corrected logbook was read; the next problem shows")
        box.value = EngineHelperSettings(nodePath: "/invented/no/node", helperPath: "/invented/no/helper.js", logbookPath: "/invented/test/trace.db")
        await controls.retry()
        #expect(controls.state == .notFound(path: "/invented/no/node"))
    }

    @Test("Shut down leaves the line at a settled state and starts nothing")
    func shutDown() async {
        let controls = EngineHelperDeskControls(connection: connection(node: "/invented/no/node", helper: "/invented/helper.js",
                                                                       logbook: "/invented/test/trace.db"))
        await controls.start()
        await controls.shutDown()
        #expect(controls.state == .notFound(path: "/invented/no/node"))
    }
}

final class SettingsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: EngineHelperSettings
    init(_ value: EngineHelperSettings) { stored = value }
    var value: EngineHelperSettings {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
