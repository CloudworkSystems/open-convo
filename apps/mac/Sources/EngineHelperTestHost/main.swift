import EngineHelperClient
import Foundation

// Test-only, never bundled: plays the app for the engine helper's kill proof
// (docs/plans/engine-join-runs.md, pull request 3). Starts one connection
// with the paths it is given, prints "running" or the status line, then, if
// asked, sends one request it never gets an answer to, and waits to be
// killed.
//
//   EngineHelperTestHost <supervisor> <node> <helper> <logbook> <work-parent> [idle|pending]

let arguments = CommandLine.arguments
guard arguments.count >= 6 else { exit(64) }
let mode = arguments.count > 6 ? arguments[6] : "idle"
let settings = EngineHelperSettings(nodePath: arguments[2], helperPath: arguments[3], logbookPath: arguments[4])
let connection = EngineHelperConnection(settings: settings, supervisorPath: arguments[1],
                                        workParent: URL(fileURLWithPath: arguments[5]), timeout: .seconds(600),
                                        realLogbook: "/invented/not-the-real/trace.db")
Task {
    let status = await connection.start()
    if case .running = status { print("running") } else { print(status.line) }
    fflush(stdout)
    if mode == "pending" {
        print("asking")
        fflush(stdout)
        _ = try? await connection.run(id: "invented-hang")
    }
}
dispatchMain()
