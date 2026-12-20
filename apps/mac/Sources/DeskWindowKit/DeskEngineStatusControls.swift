import AppKit
import Foundation

// The Desk window's native status line for the engine helper
// (docs/plans/engine-join-runs.md, pull request 4). INACTIVE:
// `DeskWindowController` shows it only when it is given a
// `DeskEngineStatusControlling`, which defaults to nil and which the app does
// not give before the plan's pull request 6, in True Convo Test only. This
// module knows nothing of the helper's modules: the line sees plain values,
// and the owner behind it (`EngineHelperDeskControls`) decides everything.

/// Why True Convo Test refused the configured memory settings before starting the helper.
public enum DeskEngineMemorySettingsRefusal: Equatable, Sendable {
    case invalidPath
    case realVault
    case realMemoryDb
    case realKeychain
}

/// The engine helper as the window shows it (the plan's "When It Goes Wrong").
public enum DeskEngineState: Equatable, Sendable {
    case notStarted
    /// The test logbook setting is empty or names the engine's real logbook.
    case notSet
    /// Memory settings name the real vault, real memory database, real Keychain, or an invalid path.
    case memorySettingsRefused(DeskEngineMemorySettingsRefusal)
    /// Safety fence settings name real `~/.tca/*`, a symlink/overlap, cloud-synced snapshots, or real Keychain.
    case fenceSettingsRefused(String)
    /// Meeting room settings are half-configured for Contract v4 or name a disallowed path or key mode.
    case roomsSettingsRefused(String)
    /// Build safe settings are half-configured for Contract v5 or name a disallowed path or key mode.
    case factorySettingsRefused(String)
    /// Node or the helper isn't at the path set.
    case notFound(path: String)
    case starting
    case running(version: String)
    /// The helper speaks another contract version; nothing is asked of it.
    case versionMismatch(seen: Int, expected: Int)
    /// Crashed, killed, stuck, or it sent something this app doesn't understand.
    case stopped
}

/// The owner, as the window's line drives it.
@MainActor
public protocol DeskEngineStatusControlling: AnyObject {
    var state: DeskEngineState { get }
    /// A retry the owner pressed is under way.
    var isRetrying: Bool { get }
    /// Called on the main thread after the state or a retry changes.
    var onChange: (@MainActor () -> Void)? { get set }
    /// One start, asked for by the owner. Nothing restarts by itself.
    func retry() async
}

/// The words of the line: plain, what happened and what the owner can do.
/// Never a raw error from Node or SQLite.
public enum DeskEngineStatusWording {
    public static let retryButton = "Retry"

    public static func line(_ state: DeskEngineState) -> String {
        switch state {
        case .notStarted: return "Engine: not started"
        case .notSet: return "Engine: not started, set a test logbook"
        case .memorySettingsRefused: return "Engine: not started, check test memory settings"
        case .fenceSettingsRefused: return "Engine: not started, check test safety fence settings"
        case .roomsSettingsRefused: return "Engine: not started, check test meeting room settings"
        case .factorySettingsRefused: return "Engine: not started, check test build safe settings"
        case .notFound(let path): return "Engine: not found (tried \(path))"
        case .starting: return "Engine: starting"
        case .running(let version): return "Engine: running (\(version))"
        case .versionMismatch(let seen, let expected):
            return "Engine: its version \(seen) doesn't match this app's version \(expected)"
        case .stopped: return "Engine: stopped"
        }
    }

    /// What the owner can do, under the line; nil when there is nothing to add.
    public static func detail(_ state: DeskEngineState) -> String? {
        switch state {
        case .notStarted, .starting, .running: return nil
        case .notSet:
            return "Set a logbook of invented jobs in True Convo Test's settings. The engine's real logbook is never read here."
        case .memorySettingsRefused(let reason):
            return "\(DeskEngineMemoryWording.settingsRefused(reason)) Update True Convo Test's settings, then press Retry."
        case .fenceSettingsRefused(let reasonText):
            return "\(reasonText) Update True Convo Test's settings, then press Retry."
        case .roomsSettingsRefused(let reasonText):
            return "\(reasonText) Update True Convo Test's settings, then press Retry."
        case .factorySettingsRefused(let reasonText):
            return "\(reasonText) Update True Convo Test's settings, then press Retry."
        case .notFound: return "Check the Node and engine helper paths in True Convo Test's settings, then press Retry."
        case .versionMismatch: return "Update the engine or this app so both use the same version. Nothing was asked of the engine."
        case .stopped: return "The engine stopped or stopped answering, and it was closed. Press Retry to start it again."
        }
    }

    /// Retry is offered only where a new start could help.
    public static func offersRetry(_ state: DeskEngineState) -> Bool {
        switch state {
        case .notStarted, .notFound, .stopped, .notSet, .memorySettingsRefused, .fenceSettingsRefused, .roomsSettingsRefused, .factorySettingsRefused, .versionMismatch: return true
        case .starting, .running: return false
        }
    }
}
