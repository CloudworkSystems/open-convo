import Darwin
import Foundation
import ParticipantProcess
import TrueConvoIdentity

/// True Convo Test's first-run helper (docs/plans/first-run-screens.md, part
/// 3), read from four settings the owner writes with `defaults write`. The
/// real app gets none (`make` answers nil), so its Desk never lists
/// `firstRun.ask`. Test gets none either while a setting is missing or
/// refused, so its Desk runs the sample setup (the plan's "Its own lane to
/// the Desk"). With all four accepted the connection is made; a helper that
/// then crashes or stalls is reported as it is.
public enum FirstRunTestSetup {
    public static let nodeKey = "FirstRunHelperNode"
    public static let scriptKey = "FirstRunHelperScript"
    public static let dirKey = "FirstRunHelperDir"
    public static let vaultKey = "FirstRunHelperVault"

    /// Whether `identity` is the test copy.
    public static func turnsOn(for identity: AppIdentity) -> Bool {
        identity.kind == .test && identity.bundleIdentifier == AppIdentity.testBundleIdentifier
    }

    /// The four settings, each "" when unset or not a string.
    public static func settings(from defaults: UserDefaults) -> FirstRunHelperSettings {
        FirstRunHelperSettings(nodePath: defaults.string(forKey: nodeKey) ?? "", helperPath: defaults.string(forKey: scriptKey) ?? "",
                               dirPath: defaults.string(forKey: dirKey) ?? "", vaultPath: defaults.string(forKey: vaultKey) ?? "")
    }

    /// Test's connection over the supervisor bundled beside `executable`,
    /// with its working folders under this user's private temporary folder;
    /// nil for every other identity, without an executable, and when the
    /// settings are missing or refused. Logs only whether it is on, never a
    /// path.
    public static func make(for identity: AppIdentity, defaults: UserDefaults, executable: URL?,
                            log: @escaping @Sendable (_ event: String, _ detail: String) -> Void) -> FirstRunHelperConnection? {
        guard turnsOn(for: identity), let executable else { return nil }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("first-run-helper", isDirectory: true)
        _ = mkdir(work.path, 0o700)
        let connection = FirstRunHelperConnection(settings: settings(from: defaults),
                                                  supervisorPath: ParticipantSupervisorLocation.besides(executable: executable),
                                                  workParent: work)
        log("first-run.wiring", connection.isOn ? "state=on" : "state=off")
        return connection.isOn ? connection : nil
    }
}
