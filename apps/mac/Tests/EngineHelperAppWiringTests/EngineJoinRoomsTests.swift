import DeskHost
@testable import DeskWindowKit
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

    @Test("DeskSession.lock transitions to locked state synchronously before slow rooms worker teardown finishes (F6)")
    @MainActor
    func deskSessionLocksBeforeWaitingForRoomWorkers() async throws {
        actor SlowRoomsLane: DeskRoomsWebViewLane {
            var stateObservedOnClose: DeskSession.State?
            private var releaseContinuation: CheckedContinuation<Void, Never>?
            private var enteredContinuation: CheckedContinuation<Void, Never>?
            private var entered = false
            private let readState: @MainActor () -> DeskSession.State

            init(readState: @escaping @MainActor () -> DeskSession.State) {
                self.readState = readState
            }

            func handle(_ request: DeskRoomsWebViewRequest) async -> HostResponse {
                .ok(request.echo, [:])
            }

            func waitUntilEntered() async {
                if entered { return }
                await withCheckedContinuation { cont in
                    enteredContinuation = cont
                }
            }

            func releaseClose() {
                releaseContinuation?.resume()
                releaseContinuation = nil
            }

            func handleWindowClosed() async {
                if entered { return }
                stateObservedOnClose = await readState()
                entered = true
                enteredContinuation?.resume()
                enteredContinuation = nil
                await withCheckedContinuation { cont in
                    releaseContinuation = cont
                }
            }
        }

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("desk-lock-f6-\(UUID().uuidString)", isDirectory: true)
        let fakeBundleDir = base.appendingPathComponent("desk-bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeBundleDir, withIntermediateDirectories: true)
        try "<!doctype html><html><body>desk</body></html>".write(
            to: fakeBundleDir.appendingPathComponent("index.html"),
            atomically: true,
            encoding: .utf8
        )
        defer { try? FileManager.default.removeItem(at: base) }
        let paths = DeskPaths(applicationSupport: base)
        var sessionRef: DeskSession?
        let slowLane = SlowRoomsLane {
            sessionRef?.state ?? .closed
        }
        let session = DeskSession(
            paths: paths,
            bundle: DeskBundleLocation(directory: fakeBundleDir, manifestURL: nil, source: .developmentFolder),
            info: HostInfo(appVersion: "1.0.0-test", hostBuild: "test"),
            roomsLane: slowLane
        )
        sessionRef = session
        await session.unlock(verifier: StubUnlockVerifier(.verified))
        #expect(session.state == .open)

        let lockTask = Task { @MainActor in
            await session.lock(reason: .lockButton)
        }
        await slowLane.waitUntilEntered()
        // F6: Desk MUST already transition `.open -> .locked` synchronously BEFORE `roomsLane.handleWindowClosed()` returns!
        #expect(session.state == .locked)
        #expect(await slowLane.stateObservedOnClose == .locked)
        await slowLane.releaseClose()
        await lockTask.value
        #expect(session.state == .locked)
        await session.close()
    }

    @Test("NativeRoomGateDecisionBroker.sanitizeEnvKeyName always satisfies CONVO-CORE ENV_KEY_NAME_RE (Round 4 P1 #1)")
    func nativeRoomGateSanitizesEnvKeyNameForDecisionsContract() throws {
        let envKeyPattern = try NSRegularExpression(pattern: "^[A-Za-z_][A-Za-z0-9_]{0,127}$")
        let samples: [(String, String)] = [
            ("PROVIDER_HOST", "127.0.0.1"),
            ("PROVIDER_HOST", "::1"),
            ("PROVIDER_HOST", "api.anthropic.com"),
            ("METERED_ROUTE", "gemini-metered"),
            ("9BAD", "café.example.com:8443/v1"),
            ("PROVIDER_HOST", String(repeating: "a.b-c", count: 40)),
        ]
        for (prefix, raw) in samples {
            let key = NativeRoomGateDecisionBroker.sanitizeEnvKeyName(prefix: prefix, raw: raw)
            let range = NSRange(location: 0, length: key.utf16.count)
            #expect(envKeyPattern.firstMatch(in: key, range: range) != nil, "Invalid keyName: \(key)")
            #expect(key.count <= 128)
        }
        #expect(NativeRoomGateDecisionBroker.sanitizeEnvKeyName(prefix: "PROVIDER_HOST", raw: "127.0.0.1") == "PROVIDER_HOST_127_0_0_1")
        #expect(NativeRoomGateDecisionBroker.sanitizeEnvKeyName(prefix: "PROVIDER_HOST", raw: "::1") == "PROVIDER_HOST___1")
        #expect(NativeRoomGateDecisionBroker.sanitizeEnvKeyName(prefix: "METERED_ROUTE", raw: "gemini-metered") == "METERED_ROUTE_GEMINI_METERED")
    }

    @Test("True Convo Test EngineJoin exposes roomsManager and reports notSet until EngineHelperRoomsDir is configured (PR 4)")
    @MainActor
    func testIdentityExposesRoomsManagerAndNotSetWhenUnconfigured() async throws {
        let suite = "com.trueconvo.test.enginejoin-rooms-pr4-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ej-test-pr4-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let paths = DeskPaths(applicationSupport: base)
        let logFn: @Sendable (String, String) -> Void = { _, _ in }
        let joined = try #require(EngineJoin.make(
            for: .test,
            paths: paths,
            executable: URL(fileURLWithPath: "/usr/bin/true"),
            defaults: defaults,
            localRoomBridge: nil,
            log: logFn
        ))
        let listed = await joined.roomsManager.listRooms(afterCursor: nil)
        #expect(listed == .failure(.notSet))

        // P1 #2: WebView rooms.list also returns "not-set" when EngineHelperRoomsDir is unset,
        // including when explicit `retryConnection: true` is requested, and refuses non-boolean retryConnection.
        let webListReq = DeskRoomsWebViewRequest(
            requestId: UUID(),
            connectionId: "conn-1",
            generation: 1,
            operation: .list,
            payload: [:]
        )
        let webListReply = await joined.roomsWebViewLane.handle(webListReq)
        #expect(webListReply.outcome == HostOutcome.refused)
        #expect(webListReply.fields["reason"] == .string("not-set"))

        let retryReq = DeskRoomsWebViewRequest(
            requestId: UUID(),
            connectionId: "conn-1",
            generation: 1,
            operation: .list,
            payload: ["retryConnection": .bool(true)]
        )
        let retryReply = await joined.roomsWebViewLane.handle(retryReq)
        #expect(retryReply.outcome == HostOutcome.refused)
        #expect(retryReply.fields["reason"] == .string("not-set"))

        let badRetryReq = DeskRoomsWebViewRequest(
            requestId: UUID(),
            connectionId: "conn-1",
            generation: 1,
            operation: .list,
            payload: ["retryConnection": .string("yes")]
        )
        let badRetryReply = await joined.roomsWebViewLane.handle(badRetryReq)
        #expect(badRetryReply.outcome == HostOutcome.refused)
        #expect(badRetryReply.fields["reason"] == .string("malformed-envelope"))

        // P1 #1: Error mapper preserves connection.status (.stopped, .versionMismatch, .roomsRefused)
        // and maps rooms-not-set on a v1-v3 running helper to .disconnected (Retry-capable) once v4 is configured.
        #expect(EngineJoinRoomsManager.mapError(EngineHelperV4Error.helper(.notRunning), status: .stopped) == .stopped)
        #expect(EngineJoinRoomsManager.mapError(EngineHelperV4Error.helper(.notRunning), status: .versionMismatch(seen: 2)) == .versionMismatch(seen: 2))
        #expect(EngineJoinRoomsManager.mapError(EngineHelperV4Error.refused(reason: "unsupported-version", operation: "rooms"), status: .versionMismatch(seen: 2)) == .versionMismatch(seen: 2))
        #expect(EngineJoinRoomsManager.mapError(EngineHelperV4Error.refused(reason: "rooms-not-set", operation: "rooms"), status: .running(version: "0.1"), setupError: nil) == .disconnected)
        #expect(EngineJoinRoomsManager.mapError(EngineHelperV4Error.refused(reason: "rooms-not-set", operation: "rooms"), status: .running(version: "0.1"), setupError: .notSet) == .notSet)
    }

    @Test("DeskWindowController opens native Room Manager via button or rooms.manageOpen only while unlocked and closes on lock (PR 4)")
    @MainActor
    func deskWindowControllerOpensAndClosesRoomManagerWithLockState() async throws {
        let suite = "com.trueconvo.test.enginejoin-rooms-win-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ej-win-pr4-\(UUID().uuidString)", isDirectory: true)
        let fakeBundleDir = base.appendingPathComponent("desk-bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeBundleDir, withIntermediateDirectories: true)
        try "<!doctype html><html><body>desk</body></html>".write(
            to: fakeBundleDir.appendingPathComponent("index.html"),
            atomically: true,
            encoding: .utf8
        )
        defer { try? FileManager.default.removeItem(at: base) }

        let paths = DeskPaths(applicationSupport: base)
        let logFn: @Sendable (String, String) -> Void = { _, _ in }
        let joined = try #require(EngineJoin.make(
            for: .test,
            paths: paths,
            executable: URL(fileURLWithPath: "/usr/bin/true"),
            defaults: defaults,
            localRoomBridge: nil,
            log: logFn
        ))
        let session = DeskSession(
            paths: paths,
            bundle: DeskBundleLocation(directory: fakeBundleDir, manifestURL: nil, source: .developmentFolder),
            info: HostInfo(appVersion: "1.0.0-test", hostBuild: "test"),
            roomsLane: joined.roomsWebViewLane
        )
        let controller = DeskWindowController(
            session: session,
            verifier: StubUnlockVerifier(.verified),
            log: logFn,
            engineStatus: joined.controls,
            engineRuns: joined.controls,
            engineRooms: joined.roomsManager
        )
        joined.setRoomManagerOpener { [weak controller] in
            _ = controller?.openEngineRooms()
        }
        // Refused while locked.
        #expect(controller.openEngineRooms() == nil)
        #expect(controller.engineRoomsWindow == nil)

        // Opens while unlocked via WebView zero-arg `rooms.manageOpen`, and closes on lock.
        await session.unlock(verifier: StubUnlockVerifier(.verified))
        #expect(session.state == DeskSession.State.open)
        let manageRequest = DeskRoomsWebViewRequest(
            requestId: UUID(),
            connectionId: "conn-1",
            generation: 1,
            operation: .manageOpen,
            payload: [:]
        )
        let manageReply = await joined.roomsWebViewLane.handle(manageRequest)
        #expect(manageReply.outcome == HostOutcome.ok)
        #expect(manageReply.fields["opened"] == .bool(true))
        #expect(controller.engineRoomsWindow != nil)

        await session.lock(reason: .lockButton)
        #expect(session.state == DeskSession.State.locked)
        #expect(controller.engineRoomsWindow == nil)
        #expect(controller.openEngineRooms() == nil)

        await session.close()
    }
}
