import CryptoKit
import Darwin
@testable import EngineHelperClient
import Foundation
import ParticipantProcess
import ParticipantSupervisorCore
import Testing

// PR 2b tests: Swift Seatbelt SBPL parity across all 4 pinned vectors
// (docs/seatbelt-sbpl-v3.json) + canonical SBPL round-trip supervisor gate +
// compilation directly from actual `fence.profile.plan` wire replies,
// Contract v3 helper launch pinning, FencedAgentCommandLineRule / WorkingFolderRule /
// EnvironmentRule, FencedToolRuntimeResolver, fail-closed ProviderHostApprovalStore vs.
// separate in-memory MeteredRouteSpendConfirmationOwner, non-spawning real-worker
// unfenced-override refusal, mandatory pre-launch snapshots, groupCleared-gated
// finish, sleep-vs-spawn race teardown, crash recovery, and automatic 30-day pruning.
//
// Invented data only; never spawns any real AI provider CLI or touches real ~/.tca or real Keychain.

private enum SBPLVectors {
    static let fileURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("../../../../docs/seatbelt-sbpl-v3.json")
        .standardizedFileURL

    static var data: Data { try! Data(contentsOf: fileURL) }

    static var root: [String: Any] {
        try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    static var cases: [[String: Any]] {
        root["cases"] as! [[String: Any]]
    }

    static func parseProfile(_ dict: [String: Any]) -> FencedSeatbeltProfile {
        FencedSeatbeltProfile(
            fenceVersion: dict["fence_version"] as! Int,
            jobId: dict["job_id"] as! String,
            home: dict["home"] as! String,
            workDir: dict["work_dir"] as! String,
            readOnly: dict["read_only"] as! [String],
            fenceCode: dict["fence_code"] as! String,
            tool: dict["tool"] as! String,
            toolHome: dict["tool_home"] as? String,
            toolDirs: dict["tool_dirs"] as! [String],
            runtimeDirs: dict["runtime_dirs"] as! [String],
            protectedNames: dict["protected_names"] as! [String],
            protectedDirs: dict["protected_dirs"] as! [String],
            network: dict["network"] as! String,
            proxyPorts: dict["proxy_ports"] as! [Int],
            denySubprocessExec: dict["deny_subprocess_exec"] as! Bool,
            allowedExecBinary: dict["allowed_exec_binary"] as? String
        )
    }
}

private final class RecordingFencedHandle: FencedAgentRunningHandle, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<FencedAgentRunExit, Never>?
    private var presetExit: FencedAgentRunExit?
    private(set) var terminateCalls = 0
    private let terminateClearsGroup: Bool

    init(immediateExit: FencedAgentRunExit? = nil, terminateClearsGroup: Bool = true) {
        self.presetExit = immediateExit
        self.terminateClearsGroup = terminateClearsGroup
    }

    func waitForExit() async -> FencedAgentRunExit {
        if let immediate = lock.withLock({ presetExit }) {
            return immediate
        }
        return await withCheckedContinuation { cont in
            lock.withLock {
                if let preset = presetExit {
                    cont.resume(returning: preset)
                } else {
                    continuation = cont
                }
            }
        }
    }

    func terminateGroup() async -> Bool {
        let cont: CheckedContinuation<FencedAgentRunExit, Never>? = lock.withLock {
            terminateCalls += 1
            let exit = FencedAgentRunExit(cleanExit: false, groupCleared: terminateClearsGroup)
            presetExit = exit
            let c = continuation
            continuation = nil
            return c
        }
        cont?.resume(returning: FencedAgentRunExit(cleanExit: false, groupCleared: terminateClearsGroup))
        return terminateClearsGroup
    }
}

/// Non-spawning recording test double (Requirement #5): records every spawn attempt
/// without ever executing an external process.
private final class RecordingFencedSpawner: FencedAgentSpawning, @unchecked Sendable {
    private let lock = NSLock()
    let supportsSimulatedUnfencedOverride: Bool
    private(set) var recordedSpecs: [FencedAgentSpawnSpec] = []
    private let spawnHook: (@Sendable (FencedAgentSpawnSpec) async -> RecordingFencedHandle)

    init(supportsSimulatedUnfencedOverride: Bool = true,
         handleFactory: @escaping @Sendable (FencedAgentSpawnSpec) -> RecordingFencedHandle = { _ in
        RecordingFencedHandle(immediateExit: FencedAgentRunExit(cleanExit: true, groupCleared: true))
    }) {
        self.supportsSimulatedUnfencedOverride = supportsSimulatedUnfencedOverride
        self.spawnHook = { spec in handleFactory(spec) }
    }

    init(supportsSimulatedUnfencedOverride: Bool = true,
         asyncSpawnHook: @escaping @Sendable (FencedAgentSpawnSpec) async -> RecordingFencedHandle) {
        self.supportsSimulatedUnfencedOverride = supportsSimulatedUnfencedOverride
        self.spawnHook = asyncSpawnHook
    }

    var spawnCount: Int { lock.withLock { recordedSpecs.count } }

    func spawn(_ spec: FencedAgentSpawnSpec) async throws -> any FencedAgentRunningHandle {
        lock.withLock { recordedSpecs.append(spec) }
        return await spawnHook(spec)
    }
}

private final class FakeFencedHelperBridge: FencedAgentHelperBridging, @unchecked Sendable {
    private let lock = NSLock()
    var failCreateSnapshot = false
    var tamperPlannedProfile: (@Sendable (inout FencedSeatbeltProfile) -> Void)?
    var activeJobIds: [String] = []
    var pruneReturnCount = 2
    var profileToReturn: FencedSeatbeltProfile

    private(set) var createdSnapshots: [String] = []
    private(set) var finishedSnapshots: [(jobId: String, status: String)] = []
    private(set) var claimedDecisions: [String] = []
    private(set) var finishedDecisions: [(decisionId: String, outcome: String)] = []
    private(set) var pruneCalls: [Int] = []

    private(set) var recordedPlanRuntimeDirs: [[String]] = []

    init(profile: FencedSeatbeltProfile) {
        self.profileToReturn = profile
    }

    func claimDecision(decisionId: String, actionId: String, digest: String) async throws -> String {
        lock.withLock { claimedDecisions.append(decisionId) }
        return "claim-\(decisionId)"
    }

    func finishDecision(decisionId: String, claimId: String, outcome: String) async throws {
        lock.withLock { finishedDecisions.append((decisionId, outcome)) }
    }

    func createSnapshot(jobId: String, workDir: String) async throws {
        if failCreateSnapshot {
            throw EngineHelperError.refused("snapshots-unreadable")
        }
        lock.withLock { createdSnapshots.append(jobId) }
    }

    func finishSnapshot(jobId: String, status: String) async throws {
        lock.withLock { finishedSnapshots.append((jobId, status)) }
    }

    func listActiveSnapshotJobIds() async throws -> [String] {
        lock.withLock { activeJobIds }
    }

    func pruneSnapshots(retentionDays: Int) async throws -> Int {
        lock.withLock { pruneCalls.append(retentionDays) }
        return pruneReturnCount
    }

    func planProfile(jobId: String,
                     workDir: String,
                     readOnly: [String],
                     tool: String,
                     toolHome: String?,
                     network: String,
                     proxyPorts: [Int],
                     denySubprocessExec: Bool,
                     allowedExecBinary: String?,
                     runtimeDirs: [String]) async throws -> FencedSeatbeltProfile {
        lock.withLock { recordedPlanRuntimeDirs.append(runtimeDirs) }
        var copy = profileToReturn
        copy.jobId = jobId
        copy.workDir = workDir
        copy.readOnly = readOnly
        copy.tool = tool
        copy.toolHome = toolHome
        if toolHome == nil { copy.toolDirs = [] }
        copy.runtimeDirs = runtimeDirs
        copy.network = network
        copy.proxyPorts = proxyPorts
        copy.denySubprocessExec = denySubprocessExec
        copy.allowedExecBinary = allowedExecBinary
        tamperPlannedProfile?(&copy)
        return copy
    }
}

private func makeTempDir(prefix: String = "pr2b-test-") throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Suite("PR 2b: Seatbelt SBPL parity, canonical supervisor gate, spend gate, and fenced launcher")
struct FencedAgentWiringTests {

    @Test("docs/seatbelt-sbpl-v3.json matches pinned SHA-256 and Swift compiler produces byte-identical SBPL for all 4 vectors")
    func seatbeltSBPLParityAllFourVectors() throws {
        let digest = SHA256.hash(data: SBPLVectors.data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        #expect(hex == FencedSeatbeltCompiler.pinnedVectorsSHA256)
        #expect(SBPLVectors.cases.count == 4)
        #expect(SBPLVectors.root["appleEventSendDenied"] as? Bool == true)
        #expect(SBPLVectors.root["automationAndClipboardDeniedMachServices"] as? [String] == FencedSeatbeltCompiler.automationAndClipboardMachServices)

        for entry in SBPLVectors.cases {
            let name = entry["name"] as! String
            let profile = SBPLVectors.parseProfile(entry["profile"] as! [String: Any])
            let expectedSBPL = entry["expectedSbpl"] as! String
            let allowUnfiltered = (profile.network == "on")

            let compiled = try FencedSeatbeltCompiler.compile(profile, allowUnfilteredNetwork: allowUnfiltered)
            #expect(compiled == expectedSBPL, "SBPL mismatch for vector \(name)")
            #expect(compiled.contains("(deny appleevent-send)\n"), "missing appleevent-send denial in \(name)")
            for svc in FencedSeatbeltCompiler.automationAndClipboardMachServices {
                #expect(compiled.contains("(global-name \"\(svc)\")"), "missing \(svc) denial in \(name)")
            }
            #expect(FencedSeatbeltCompiler.verify(expectedSBPL, against: profile, allowUnfilteredNetwork: allowUnfiltered))

            // Dropping Apple Events or pasteboard denials MUST fail both verify() and isPinned()
            let droppedAE = expectedSBPL.replacingOccurrences(of: "(deny appleevent-send)\n", with: "")
            #expect(!FencedSeatbeltCompiler.verify(droppedAE, against: profile, allowUnfilteredNetwork: allowUnfiltered))
            let droppedPasteboard = expectedSBPL.replacingOccurrences(of: "(global-name \"com.apple.pasteboard.1\") ", with: "")
            #expect(!FencedSeatbeltCompiler.verify(droppedPasteboard, against: profile, allowUnfilteredNetwork: allowUnfiltered))

            if profile.network == "on" {
                do {
                    _ = try FencedSeatbeltCompiler.compile(profile, allowUnfilteredNetwork: false)
                    Issue.record("expected network: on to be refused in Test mode")
                } catch let err as FencedSeatbeltError {
                    #expect(err == .unfilteredNetworkRefused)
                }
            } else {
                let workerBin = profile.allowedExecBinary ?? "/opt/invented/bin/worker"
                let args = FencedAgentCommandLineRule.arguments(sbpl: compiled, workerBinary: workerBin, workerArguments: ["--help"])
                #expect(FencedAgentCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: args), "supervisor rejected vector \(name)")

                // P0-1 regression: trailing Seatbelt overrides, unix socket rules, or mismatched exec binary MUST be rejected!
                for tampered in [
                    compiled + "(allow default)\n",
                    compiled + "(allow file-read* file-read-data (subpath \"/\"))\n",
                    compiled + "(allow network-outbound (local unix))\n",
                    compiled + "(allow mach-lookup)\n",
                ] {
                    let badArgs = FencedAgentCommandLineRule.arguments(sbpl: tampered, workerBinary: workerBin)
                    #expect(!FencedAgentCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: badArgs))
                }
                if profile.denySubprocessExec {
                    let wrongBinArgs = FencedAgentCommandLineRule.arguments(sbpl: compiled, workerBinary: "/opt/invented/bin/other")
                    #expect(!FencedAgentCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: wrongBinArgs))
                }
            }
        }
    }

    @Test("P0-2 & P2-10 regressions: FencedSeatbeltCompiler rejects broad roots (including fenceCode/home), missing protected supersets, duplicate ports, and bad exec rules")
    func compilerRejectsBroadRootsAndTamperedProfiles() throws {
        let valid = SBPLVectors.parseProfile(SBPLVectors.cases[1]["profile"] as! [String: Any])

        // Broad fenceCode, home, readOnly, and workDir rejected
        for mutate: (inout FencedSeatbeltProfile) -> Void in [
            { $0.fenceCode = "/" },
            { $0.fenceCode = "/Users/invented" },
            { $0.fenceCode = "/Users/Shared" },
            { $0.home = "/" },
            { $0.readOnly = ["/Users/Shared"] },
            { $0.readOnly = ["/opt/homebrew"] },
            { $0.workDir = "/tmp" },
            { $0.fenceCode = "/Users/invented/.ssh" },
            { $0.protectedNames.removeAll { $0 == ".env" } },
            { $0.protectedDirs.removeAll { $0.hasSuffix("/.ssh") } },
            { $0.protectedDirs.removeAll { $0.hasSuffix("/.claude") } }, // isolated toolHome must keep real ~/.claude protected
            { $0.proxyPorts = [18080, 18080] },
            { $0.denySubprocessExec = true; $0.allowedExecBinary = nil },
            { $0.denySubprocessExec = false; $0.allowedExecBinary = "/opt/invented/bin/codex" },
            { $0.protectedNames.append("bad/slash") },
            { $0.fenceCode = "/Users/invented/.tca/fence" },
            { $0.readOnly = ["/Users/invented/.tca/notes"] },
        ] {
            var bad = valid
            mutate(&bad)
            #expect((try? FencedSeatbeltCompiler.compile(bad, allowUnfilteredNetwork: false)) == nil)
        }

        // P1-A: Even if a profile used a different `home`, isPinned MUST refuse any granted path overlapping realHome/.tca!
        let compiledValid = try FencedSeatbeltCompiler.compile(valid, allowUnfilteredNetwork: false)
        // Suppose realHome is "/Users/invented/work" so realHome/.tca is unrelated, OR construct a profile whose fenceCode is inside realHome/.tca:
        var tcaEscape = valid
        tcaEscape.fenceCode = "/Users/other-real-owner/.tca/fence"
        let compiledEscape = try FencedSeatbeltCompiler.compile(tcaEscape, allowUnfilteredNetwork: false)
        let escapeArgs = FencedAgentCommandLineRule.arguments(sbpl: compiledEscape, workerBinary: "/opt/invented/bin/worker")
        #expect(!FencedAgentCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: escapeArgs, realHome: "/Users/other-real-owner"))
        let validArgs = FencedAgentCommandLineRule.arguments(sbpl: compiledValid, workerBinary: "/opt/invented/bin/worker")
        #expect(FencedAgentCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: validArgs, realHome: "/Users/other-real-owner"))
    }

    @Test("Swift Seatbelt compiler validates and compiles directly from an actual fence.profile.plan Contract v3 wire reply")
    func compileDirectlyFromFenceProfilePlanWireReply() throws {
        let v3URL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../../../docs/engine-helper-v3.json")
            .standardizedFileURL
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: v3URL)) as! [String: Any]
        let allCases = root["cases"] as! [[String: Any]]
        let planCase = try #require(allCases.first { entry in
            let expect = entry["expect"] as? [String: Any]
            return expect?["operation"] as? String == "fence.profile.plan" && expect?["outcome"] as? String == "ok"
        })
        let expectObj = planCase["expect"] as! [String: Any]
        let replyBytes = try JSONSerialization.data(withJSONObject: expectObj)
        let reqId = expectObj["requestId"] as! String

        let decoded = try EngineHelperCodecV3.decode(EngineHelperFenceProfileReply.self, replyBytes, id: reqId, operation: "fence.profile.plan").get()
        let seatbeltProfile = decoded.profile.toSeatbeltProfile()
        let compiledSBPL = try FencedSeatbeltCompiler.compile(seatbeltProfile, allowUnfilteredNetwork: false)

        #expect(FencedSeatbeltCompiler.parseAndVerifyCanonicalSBPL(compiledSBPL) != nil)
        #expect(FencedSeatbeltCompiler.verify(compiledSBPL, against: seatbeltProfile, allowUnfilteredNetwork: false))
    }

    @Test("EngineHelperCommandLineRule pins Contract v3 argv, preserves v1/v2, and refuses real keychain")
    func helperCommandLineRuleV3() {
        let v3Args = EngineHelperCommandLineRule.argumentsV3(
            nodePath: "/opt/homebrew/bin/node",
            helperPath: "/tmp/helper/main.js",
            logbookPath: "/tmp/test/trace.db",
            vaultDir: "/tmp/test/vault",
            memoryDbPath: "/tmp/test/memory.db",
            decisionsDir: "/tmp/test/decisions",
            decisionsStorePath: "/tmp/test/state/head.json",
            snapshotsDir: "/tmp/test/snapshots",
            keysMode: "test-keychain"
        )
        #expect(EngineHelperCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: v3Args))

        var badKeyMode = v3Args
        badKeyMode[19] = "keychain"
        #expect(!EngineHelperCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: badKeyMode))

        let v1Args = EngineHelperCommandLineRule.arguments(
            nodePath: "/opt/homebrew/bin/node",
            helperPath: "/tmp/helper/main.js",
            logbookPath: "/tmp/test/trace.db"
        )
        #expect(EngineHelperCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: v1Args))
    }

    @Test("P1-6 regression: FencedAgentEnvironmentRule strips secrets, real HOME, and dangerous loader/shell vars even with tca-placeholder-*")
    func fencedEnvironmentRuleStripsSecretsAndDangerousVars() throws {
        let fakeRealHome = "/Users/invented-real-owner"
        let built = try #require(FencedAgentEnvironmentRule.build(
            inherited: [
                "USER=invented",
                "LANG=en_US.UTF-8",
                "INHERITED_LIVE_CREDENTIAL=real-value-must-never-pass",
                "HOME=\(fakeRealHome)",
            ],
            workDir: "/tmp/invented-work",
            toolHome: "/tmp/invented-tool-home",
            proxyPort: 18080,
            baseURLOverrides: ["MODEL_GATEWAY_BASE_URL": "http://127.0.0.1:18080/v1"],
            placeholderBindings: ["MODEL_GATEWAY_KEY": "tca-placeholder-job-1"],
            realHome: fakeRealHome
        ))

        #expect(built.contains("HOME=/tmp/invented-tool-home"))
        #expect(built.contains("TMPDIR=/tmp/invented-work"))
        #expect(built.contains("HTTP_PROXY=http://127.0.0.1:18080"))
        #expect(built.contains("MODEL_GATEWAY_BASE_URL=http://127.0.0.1:18080/v1"))
        #expect(built.contains("MODEL_GATEWAY_KEY=tca-placeholder-job-1"))
        #expect(!built.contains { $0.contains("real-value-must-never-pass") })
        #expect(!built.contains { $0.contains(fakeRealHome) })

        // Real $HOME as toolHome MUST be refused
        #expect(FencedAgentEnvironmentRule.build(
            inherited: [], workDir: "/tmp/invented-work", toolHome: fakeRealHome, proxyPort: 18080, realHome: fakeRealHome
        ) == nil)

        // Dangerous env var names with tca-placeholder-* MUST be refused in both build and sanitize
        for badVar in ["NODE_OPTIONS", "BASH_ENV", "DYLD_INSERT_LIBRARIES", "GIT_SSH_COMMAND", "SSL_CERT_FILE", "PATH", "HOME"] {
            #expect(FencedAgentEnvironmentRule.build(
                inherited: [], workDir: "/tmp/invented-work", toolHome: "/tmp/invented-tool-home", proxyPort: 18080,
                placeholderBindings: [badVar: "tca-placeholder-sneaky"], realHome: fakeRealHome
            ) == nil, "build must refuse \(badVar)")

            let sanitized = FencedAgentEnvironmentRule.sanitizeSupervisorEnvironment(
                ["\(badVar)=tca-placeholder-sneaky", "HOME=\(fakeRealHome)", "MODEL_GATEWAY_KEY=tca-placeholder-ok"],
                realHome: fakeRealHome
            )
            #expect(!sanitized.contains { $0.hasPrefix("\(badVar)=tca-placeholder-sneaky") }, "sanitize must drop \(badVar)")
            #expect(!sanitized.contains { $0 == "HOME=\(fakeRealHome)" })
            #expect(sanitized.contains("MODEL_GATEWAY_KEY=tca-placeholder-ok"))
        }

        // Non-_BASE_URL override key or query string or non-loopback URL MUST be refused
        #expect(FencedAgentEnvironmentRule.build(
            inherited: [], workDir: "/tmp/invented-work", toolHome: "/tmp/invented-tool-home", proxyPort: 18080,
            baseURLOverrides: ["PATH": "http://127.0.0.1:18080"], realHome: fakeRealHome
        ) == nil)
        #expect(FencedAgentEnvironmentRule.build(
            inherited: [], workDir: "/tmp/invented-work", toolHome: "/tmp/invented-tool-home", proxyPort: 18080,
            baseURLOverrides: ["MODEL_GATEWAY_BASE_URL": "http://127.0.0.1:18080/v1?x=1"], realHome: fakeRealHome
        ) == nil)
        #expect(FencedAgentEnvironmentRule.build(
            inherited: [], workDir: "/tmp/invented-work", toolHome: "/tmp/invented-tool-home", proxyPort: 18080,
            baseURLOverrides: ["MODEL_GATEWAY_BASE_URL": "https://outside.example.invalid/v1"], realHome: fakeRealHome
        ) == nil)
    }

    @Test("Requirement #10: FencedToolRuntimeResolver resolves narrow Cellar package root without reopening /opt/homebrew and refuses ~/.tca")
    func toolRuntimeResolverNarrowsDirectories() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let realTcaBin = fakeHome.appendingPathComponent(".tca/bin/tool")
        try FileManager.default.createDirectory(at: realTcaBin.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: realTcaBin.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])

        do {
            _ = try FencedToolRuntimeResolver.resolveRuntimeDirectories(forBinary: realTcaBin.path, home: fakeHome.path)
            Issue.record("expected binary inside ~/.tca to be refused")
        } catch let err as FencedToolRuntimeResolver.ResolutionError {
            #expect(err == .refusedRealTcaPath)
        }

        let cellarBin = root.appendingPathComponent("homebrew/Cellar/invented-cli/1.2.3/bin/invented-cli")
        try FileManager.default.createDirectory(at: cellarBin.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: cellarBin.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])

        let dirs = try FencedToolRuntimeResolver.resolveRuntimeDirectories(forBinary: cellarBin.path, home: fakeHome.path)
        #expect(dirs.count == 1)
        #expect(dirs[0].hasSuffix("/homebrew/Cellar/invented-cli/1.2.3"))
    }

    @Test("Requirement #15 & P2-9: Persisted host approval fails closed on symlinks/corrupt JSON while MeteredRouteSpendConfirmation stays strictly in-memory")
    func persistedHostApprovalVsInMemoryMeteredSpend() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let approvalFile = root.appendingPathComponent("host-approvals.json")
        let store1 = ProviderHostApprovalStore(fileURL: approvalFile)
        #expect(!store1.isApproved(providerId: "gemini", host: "mock-vendor.example.invalid"))
        try store1.approve(providerId: "  Gemini ", host: " Mock-Vendor.Example.Invalid ")

        // Reload from disk -> host approval persists across relaunch with trimmed/case-normalized lookup
        let store2 = ProviderHostApprovalStore(fileURL: approvalFile)
        #expect(store2.isApproved(providerId: "gemini", host: "mock-vendor.example.invalid"))
        #expect(store2.isApproved(providerId: " GEMINI ", host: "MOCK-VENDOR.EXAMPLE.INVALID "))
        #expect(!store2.isApproved(providerId: "muse", host: "mock-vendor.example.invalid"))

        // P2-9: Corrupt JSON file MUST NOT be silently overwritten!
        let corruptFile = root.appendingPathComponent("corrupt-approvals.json")
        try Data("{not valid json".utf8).write(to: corruptFile)
        let corruptStore = ProviderHostApprovalStore(fileURL: corruptFile)
        #expect(corruptStore.isUnreadable == true)
        do {
            _ = try corruptStore.approve(providerId: "gemini", host: "mock-vendor.example.invalid")
            Issue.record("expected corrupt store write refusal")
        } catch let err as ProviderHostApprovalStore.StoreError {
            #expect(err == .corruptStoreRefused)
        }
        #expect(String(decoding: try Data(contentsOf: corruptFile), as: UTF8.self) == "{not valid json")

        // P2-9: Symlinked store path MUST be refused
        let symFile = root.appendingPathComponent("sym-approvals.json")
        try FileManager.default.createSymbolicLink(atPath: symFile.path, withDestinationPath: approvalFile.path)
        let symStore = ProviderHostApprovalStore(fileURL: symFile)
        #expect(symStore.isUnreadable == true)

        // Separate in-memory per-launch MeteredRouteSpendConfirmationOwner (workspaceCenter required!)
        let distCenter = NotificationCenter()
        let wsCenter = NotificationCenter()
        let spendOwner = MeteredRouteSpendConfirmationOwner(distributedCenter: distCenter, workspaceCenter: wsCenter)
        spendOwner.startEndSignals()

        #expect(spendOwner.confirmExplicitly(providerId: "gemini", chargeableRoute: "metered-api", isAutomaticFallback: true) == nil)
        #expect(spendOwner.confirmExplicitly(providerId: "gemini", chargeableRoute: "metered-api") != nil)
        #expect(spendOwner.isConfirmed(providerId: "gemini", chargeableRoute: "metered-api"))
        #expect(!spendOwner.isConfirmed(providerId: "gemini", chargeableRoute: "metered-api", isAutomaticFallback: true))
        #expect(!spendOwner.isConfirmed(providerId: "muse", chargeableRoute: "metered-api"))

        distCenter.post(name: PaidUsageEndSignals.screenLocked, object: nil)
        #expect(!spendOwner.isConfirmed(providerId: "gemini", chargeableRoute: "metered-api"))

        #expect(spendOwner.confirmExplicitly(providerId: "gemini", chargeableRoute: "metered-api") != nil)
        wsCenter.post(name: PaidUsageEndSignals.willSleep, object: nil)
        #expect(!spendOwner.isConfirmed(providerId: "gemini", chargeableRoute: "metered-api"))

        #expect(spendOwner.confirmExplicitly(providerId: "gemini", chargeableRoute: "metered-api") != nil)
        wsCenter.post(name: PaidUsageEndSignals.willPowerOff, object: nil)
        #expect(!spendOwner.isConfirmed(providerId: "gemini", chargeableRoute: "metered-api"))

        let freshLaunchSpend = MeteredRouteSpendConfirmationOwner(workspaceCenter: wsCenter)
        #expect(!freshLaunchSpend.isConfirmed(providerId: "gemini", chargeableRoute: "metered-api"))
    }

    @Test("Requirement #5, P1-3, P1-4: Real provider unfenced override, missing host approval, tampered profile, and bad request paths refused with zero spawns")
    func launcherSecurityGatesRefuseBeforeSpawn() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome.appendingPathComponent(".tca"), withIntermediateDirectories: true)
        let workDir = root.appendingPathComponent("work-job", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        let baseProfile = SBPLVectors.parseProfile(SBPLVectors.cases[1]["profile"] as! [String: Any])
        let helper = FakeFencedHelperBridge(profile: baseProfile)
        let spawner = RecordingFencedSpawner()
        let wsCenter = NotificationCenter()
        let hostStore = ProviderHostApprovalStore(fileURL: root.appendingPathComponent("hosts.json"))
        let spendOwner = MeteredRouteSpendConfirmationOwner(workspaceCenter: wsCenter)
        let launcher = FencedAgentLauncher(
            helper: helper,
            spawner: spawner,
            hostApprovals: hostStore,
            meteredSpend: spendOwner,
            workspaceCenter: wsCenter,
            home: fakeHome.path,
            runtimeDirResolver: { _, _ in [] }
        )

        let approvedOverride = FencedAgentUnfencedOverrideApproval(
            decisionId: "dec-override-1",
            actionId: "fence.unfenced-override:job-real-1",
            digest: String(repeating: "1", count: 64)
        )

        // 1. Real provider unfenced override refused BEFORE spawn (spawnCount == 0)
        do {
            _ = try await launcher.run(FencedAgentJobRequest(
                jobId: "job-real-1",
                workerKind: .realProvider(id: "claude"),
                workerBinary: "/opt/invented/bin/fake-provider",
                workDir: workDir.path,
                providerHost: "mock-vendor.example.invalid",
                unfencedOverride: approvedOverride
            ))
            Issue.record("expected real provider unfenced override refusal")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .realProviderUnfencedOverrideRefused(providerId: "claude"))
        }
        #expect(spawner.spawnCount == 0)

        // 2. P1-4: Real provider with network: "proxy" and nil providerHost refused!
        do {
            _ = try await launcher.run(FencedAgentJobRequest(
                jobId: "job-no-host",
                workerKind: .realProvider(id: "claude"),
                workerBinary: "/opt/invented/bin/fake-provider",
                workDir: workDir.path,
                providerHost: nil,
                network: "proxy",
                proxyPorts: [18080]
            ))
            Issue.record("expected missing providerHost refusal")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .providerHostNotApproved(providerId: "claude", host: ""))
        }
        #expect(spawner.spawnCount == 0)

        // 3. P1-3: Request workDir inside real ~/.tca refused BEFORE createSnapshot!
        do {
            _ = try await launcher.run(FencedAgentJobRequest(
                jobId: "job-bad-tca",
                workerKind: .simulatedTestWorker,
                workerBinary: "/opt/invented/bin/fake-worker",
                workDir: fakeHome.appendingPathComponent(".tca/work").path,
                unfencedOverride: approvedOverride
            ))
            Issue.record("expected real ~/.tca workDir refusal")
        } catch let err as FencedAgentLaunchError {
            if case .invalidRequestPath = err {} else { Issue.record("unexpected error \(err)") }
        }
        #expect(helper.createdSnapshots.isEmpty && spawner.spawnCount == 0)

        // 4. P1-3 & P1-A: Tampered planProfile reply flipping denySubprocessExec, escaping toolDirs outside toolHome, or touching real ~/.tca throws .profileMismatch!
        helper.tamperPlannedProfile = { prof in prof.denySubprocessExec = false }
        do {
            _ = try await launcher.run(FencedAgentJobRequest(
                jobId: "job-tamper",
                workerKind: .simulatedTestWorker,
                workerBinary: "/opt/invented/bin/codex",
                workDir: workDir.path,
                network: "proxy",
                proxyPorts: [18080],
                denySubprocessExec: true,
                allowedExecBinary: "/opt/invented/bin/codex"
            ))
            Issue.record("expected tampered profile mismatch refusal")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .profileMismatch("denySubprocessExec"))
        }

        let toolHomeDir = root.appendingPathComponent("isolated-tool-home", isDirectory: true)
        try FileManager.default.createDirectory(at: toolHomeDir, withIntermediateDirectories: true)
        helper.tamperPlannedProfile = { prof in prof.toolDirs = ["/Users/invented/unrelated-project"] }
        do {
            _ = try await launcher.run(FencedAgentJobRequest(
                jobId: "job-tamper-tooldir",
                workerKind: .simulatedTestWorker,
                workerBinary: "/opt/invented/bin/worker",
                workDir: workDir.path,
                toolHome: toolHomeDir.path,
                network: "proxy",
                proxyPorts: [18080]
            ))
            Issue.record("expected escaped toolDirs refusal")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .profileMismatch("toolDirs"))
        }

        let fakeRealTcaFence = fakeHome.appendingPathComponent(".tca/fence").path
        helper.tamperPlannedProfile = { prof in prof.fenceCode = fakeRealTcaFence }
        do {
            _ = try await launcher.run(FencedAgentJobRequest(
                jobId: "job-tamper-tca-fence",
                workerKind: .simulatedTestWorker,
                workerBinary: "/opt/invented/bin/worker",
                workDir: workDir.path,
                network: "proxy",
                proxyPorts: [18080]
            ))
            Issue.record("expected real ~/.tca fenceCode refusal")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .profileMismatch("fenceCode"))
        }
        helper.tamperPlannedProfile = nil
        #expect(spawner.spawnCount == 0)

        // 5. Simulated worker with approved override succeeds, forwards stdinData (P2-A), and consumes single-use claim
        let payloadBytes = Data("invented prompt input\n".utf8)
        let simOutcome = try await launcher.run(FencedAgentJobRequest(
            jobId: "job-sim-1",
            workerKind: .simulatedTestWorker,
            workerBinary: "/opt/invented/bin/fake-worker",
            workDir: workDir.path,
            unfencedOverride: approvedOverride,
            stdinData: payloadBytes
        ))
        #expect(simOutcome.fenced == false)
        #expect(simOutcome.snapshotStatus == "completed")
        #expect(spawner.spawnCount == 1)
        #expect(spawner.recordedSpecs.first?.stdinData == payloadBytes)
        #expect(helper.claimedDecisions == ["dec-override-1"])
        #expect(helper.finishedDecisions.count == 1)
    }

    @Test("Requirement #6 & P1-5: Uncleared group keeps lock, sleep-during-spawn race terminates handle immediately, crash recovery & 30-day prune work")
    func unclearedGroupSleepSpawnRaceCrashRecoveryAndPrune() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        let workDir1 = root.appendingPathComponent("work-1", isDirectory: true)
        let workDir2 = root.appendingPathComponent("work-2", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workDir2, withIntermediateDirectories: true)

        let baseProfile = SBPLVectors.parseProfile(SBPLVectors.cases[1]["profile"] as! [String: Any])
        let wsCenter = NotificationCenter()
        let hostStore = ProviderHostApprovalStore(fileURL: root.appendingPathComponent("hosts.json"))
        let spendOwner = MeteredRouteSpendConfirmationOwner(workspaceCenter: wsCenter)

        // 1. Uncleared process group (`groupCleared == false`) refuses finish & keeps workspace locked
        let unclearedHelper = FakeFencedHelperBridge(profile: baseProfile)
        let spawner1 = RecordingFencedSpawner { _ in
            RecordingFencedHandle(immediateExit: FencedAgentRunExit(cleanExit: false, groupCleared: false))
        }
        let launcher1 = FencedAgentLauncher(
            helper: unclearedHelper, spawner: spawner1, hostApprovals: hostStore,
            meteredSpend: spendOwner, workspaceCenter: wsCenter, home: fakeHome.path,
            runtimeDirResolver: { _, _ in [] }
        )
        do {
            _ = try await launcher1.run(FencedAgentJobRequest(
                jobId: "job-uncleared",
                workerKind: .simulatedTestWorker,
                workerBinary: "/opt/invented/bin/worker",
                workDir: workDir1.path,
                network: "proxy",
                proxyPorts: [18080]
            ))
            Issue.record("expected uncleared group error")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .processGroupUncleared(jobId: "job-uncleared"))
        }
        #expect(unclearedHelper.finishedSnapshots.isEmpty)
        #expect(await launcher1.isWorkspaceLocked(forJobId: "job-uncleared") == true)

        do {
            _ = try await launcher1.run(FencedAgentJobRequest(
                jobId: "job-second",
                workerKind: .simulatedTestWorker,
                workerBinary: "/opt/invented/bin/worker",
                workDir: workDir1.path,
                network: "proxy",
                proxyPorts: [18080]
            ))
            Issue.record("expected workspaceBusy for second writer")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .workspaceBusy(workDir1.path))
        }

        // 2. P1-5 race regression: sleep fires WHILE `spawner.spawn` is suspended -> freshly spawned handle MUST be terminated immediately!
        let raceCenter = NotificationCenter()
        let raceHelper = FakeFencedHelperBridge(profile: baseProfile)
        let spawnedHandle = RecordingFencedHandle(immediateExit: nil, terminateClearsGroup: true)
        let raceSpawner = RecordingFencedSpawner { _ in
            // Deliver macOS willSleepNotification right in the middle of spawn!
            raceCenter.post(name: PaidUsageEndSignals.willSleep, object: nil)
            try? await Task.sleep(for: .milliseconds(30))
            return spawnedHandle
        }
        let raceLauncher = FencedAgentLauncher(
            helper: raceHelper, spawner: raceSpawner, hostApprovals: hostStore,
            meteredSpend: spendOwner, workspaceCenter: raceCenter, home: fakeHome.path,
            runtimeDirResolver: { _, _ in [] }
        )
        await raceLauncher.startSleepObserver()
        let raceOutcome = try await raceLauncher.run(FencedAgentJobRequest(
            jobId: "job-sleep-race",
            workerKind: .simulatedTestWorker,
            workerBinary: "/opt/invented/bin/worker",
            workDir: workDir2.path,
            network: "proxy",
            proxyPorts: [18080]
        ))
        #expect(raceOutcome.interruptedBySleep == true)
        #expect(raceOutcome.snapshotStatus == "interrupted")
        #expect(spawnedHandle.terminateCalls == 1)
        await raceLauncher.stopSleepObserver()

        // 3. Startup crash recovery & 30-day automatic prune
        raceHelper.activeJobIds = ["dead-job-1", "live-job-2"]
        let recovered = try await raceLauncher.recoverInterruptedActiveSnapshots { $0 == "live-job-2" }
        #expect(recovered == ["dead-job-1"])

        let scheduler = FencedSnapshotPruneScheduler(helper: raceHelper, retentionDays: 30, interval: .seconds(3600))
        await scheduler.start()
        #expect(await scheduler.pruneRuns == 1)
        #expect(await scheduler.totalRemoved == 2)
        #expect(raceHelper.pruneCalls == [30])
        await scheduler.stop()
    }

    @Test("F1/F2/F3/F5 regressions: store protectedDirs + expectedFenceCode + untrusted runtimeDirs refused, resolved Cellar runtime reaches compiled SBPL, writable:false still snapshots/locks, and unsupported spawner never burns override claim")
    func pr364ReviewFindingsRegressions() async throws {
        let root = try makeTempDir(prefix: "pr2b-f1-f5-")
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let workDir = root.appendingPathComponent("scratch-work", isDirectory: true)
        let projectRO = root.appendingPathComponent("project-ro", isDirectory: true)
        let expectedFence = root.appendingPathComponent("repo/tools/fence", isDirectory: true)
        let wrongFence = root.appendingPathComponent("other/fence", isDirectory: true)
        let cellarRoot = root.appendingPathComponent("homebrew/Cellar/invented-cli/1.0.0", isDirectory: true)
        let cellarBinDir = cellarRoot.appendingPathComponent("bin", isDirectory: true)
        let decisionsDir = root.appendingPathComponent("stores/decisions", isDirectory: true)
        let vaultDir = root.appendingPathComponent("stores/vault", isDirectory: true)
        let snapshotsDir = root.appendingPathComponent("stores/snapshots", isDirectory: true)
        let hostStoreFile = root.appendingPathComponent("host-approvals.json")
        for dir in [fakeHome, workDir, projectRO, expectedFence, wrongFence, cellarBinDir, decisionsDir, vaultDir, snapshotsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let cellarBinary = cellarBinDir.appendingPathComponent("worker")
        try Data("#!/bin/sh\n".utf8).write(to: cellarBinary)

        var baseProfile = SBPLVectors.parseProfile(SBPLVectors.cases[1]["profile"] as! [String: Any])
        baseProfile.home = fakeHome.path
        baseProfile.workDir = workDir.path
        baseProfile.readOnly = [projectRO.path]
        baseProfile.fenceCode = expectedFence.path
        baseProfile.toolHome = nil
        baseProfile.toolDirs = []
        baseProfile.protectedDirs = (FencedSeatbeltCompiler.mandatoryProtectedHomeSubdirs + FencedSeatbeltCompiler.allToolHomeSubdirs)
            .map { fakeHome.appendingPathComponent($0).path }
            + [decisionsDir.path, vaultDir.path, snapshotsDir.path]

        let hostStore = ProviderHostApprovalStore(fileURL: hostStoreFile)
        let spendOwner = MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter())

        // F1a: Tampered helper adding untrusted ~/Documents to runtimeDirs MUST be refused with zero spawns
        let docsDir = fakeHome.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        let helperUntrustedRT = FakeFencedHelperBridge(profile: baseProfile)
        helperUntrustedRT.tamperPlannedProfile = { p in p.runtimeDirs = [docsDir.path] }
        let spawnerF1 = RecordingFencedSpawner()
        let launcherF1 = FencedAgentLauncher(
            helper: helperUntrustedRT, spawner: spawnerF1, hostApprovals: hostStore,
            meteredSpend: spendOwner, workspaceCenter: NotificationCenter(), home: fakeHome.path,
            expectedFenceCode: expectedFence.path,
            requiredProtectedStorePaths: [decisionsDir.path, vaultDir.path, snapshotsDir.path],
            runtimeDirResolver: { _, _ in [cellarRoot.path] }
        )
        do {
            _ = try await launcherF1.run(FencedAgentJobRequest(
                jobId: "job-untrusted-rt", workerKind: .simulatedTestWorker, workerBinary: cellarBinary.path,
                workDir: workDir.path, readOnly: [projectRO.path], network: "proxy", proxyPorts: [18080]
            ))
            Issue.record("expected untrusted runtimeDirs refusal")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .profileMismatch("runtimeDirs"))
        }
        #expect(spawnerF1.spawnCount == 0)

        // F1b: Wrong fenceCode MUST be refused with zero spawns
        let helperWrongFence = FakeFencedHelperBridge(profile: baseProfile)
        helperWrongFence.tamperPlannedProfile = { p in p.fenceCode = wrongFence.path }
        let launcherWrongFence = FencedAgentLauncher(
            helper: helperWrongFence, spawner: spawnerF1, hostApprovals: hostStore,
            meteredSpend: spendOwner, workspaceCenter: NotificationCenter(), home: fakeHome.path,
            expectedFenceCode: expectedFence.path,
            requiredProtectedStorePaths: [decisionsDir.path, vaultDir.path, snapshotsDir.path],
            runtimeDirResolver: { _, _ in [cellarRoot.path] }
        )
        do {
            _ = try await launcherWrongFence.run(FencedAgentJobRequest(
                jobId: "job-wrong-fence", workerKind: .simulatedTestWorker, workerBinary: cellarBinary.path,
                workDir: workDir.path, readOnly: [projectRO.path], network: "proxy", proxyPorts: [18080]
            ))
            Issue.record("expected wrong fenceCode refusal")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .profileMismatch("fenceCode"))
        }
        #expect(spawnerF1.spawnCount == 0)

        // F1c: Missing required helper store (vaultDir) from protectedDirs MUST be refused with zero spawns
        let helperMissingStore = FakeFencedHelperBridge(profile: baseProfile)
        helperMissingStore.tamperPlannedProfile = { p in p.protectedDirs.removeAll { $0 == vaultDir.path } }
        let launcherMissingStore = FencedAgentLauncher(
            helper: helperMissingStore, spawner: spawnerF1, hostApprovals: hostStore,
            meteredSpend: spendOwner, workspaceCenter: NotificationCenter(), home: fakeHome.path,
            expectedFenceCode: expectedFence.path,
            requiredProtectedStorePaths: [decisionsDir.path, vaultDir.path, snapshotsDir.path],
            runtimeDirResolver: { _, _ in [cellarRoot.path] }
        )
        do {
            _ = try await launcherMissingStore.run(FencedAgentJobRequest(
                jobId: "job-missing-store", workerKind: .simulatedTestWorker, workerBinary: cellarBinary.path,
                workDir: workDir.path, readOnly: [projectRO.path], network: "proxy", proxyPorts: [18080]
            ))
            Issue.record("expected missing protectedDirs store refusal")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .profileMismatch("protectedDirs"))
        }
        #expect(spawnerF1.spawnCount == 0)

        // F2 + F3: Resolved Cellar runtime root reaches compiled SBPL, AND writable:false STILL creates snapshot + locks workDir!
        let helperGood = FakeFencedHelperBridge(profile: baseProfile)
        let spawnerGood = RecordingFencedSpawner()
        let launcherGood = FencedAgentLauncher(
            helper: helperGood, spawner: spawnerGood, hostApprovals: hostStore,
            meteredSpend: spendOwner, workspaceCenter: NotificationCenter(), home: fakeHome.path,
            expectedFenceCode: expectedFence.path,
            requiredProtectedStorePaths: [decisionsDir.path, vaultDir.path, snapshotsDir.path],
            runtimeDirResolver: { _, _ in [cellarRoot.path] }
        )
        // writable: false without a disjoint readOnly folder is refused
        do {
            _ = try await launcherGood.run(FencedAgentJobRequest(
                jobId: "job-ro-bad", workerKind: .simulatedTestWorker, workerBinary: cellarBinary.path,
                workDir: workDir.path, readOnly: [], network: "proxy", proxyPorts: [18080], writable: false
            ))
            Issue.record("expected readOnlyJobRequiresDisjointReadOnlyFolder")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .readOnlyJobRequiresDisjointReadOnlyFolder)
        }
        // writable: false with disjoint readOnly succeeds, snapshots workDir, AND includes resolved Cellar root in compiled SBPL!
        let roOutcome = try await launcherGood.run(FencedAgentJobRequest(
            jobId: "job-ro-good", workerKind: .simulatedTestWorker, workerBinary: cellarBinary.path,
            workDir: workDir.path, readOnly: [projectRO.path], network: "proxy", proxyPorts: [18080], writable: false
        ))
        #expect(roOutcome.snapshotStatus == "completed")
        #expect(helperGood.createdSnapshots == ["job-ro-good"])
        #expect(helperGood.recordedPlanRuntimeDirs == [[cellarRoot.path]])
        let compiledSBPL = try #require(spawnerGood.recordedSpecs.first?.compiledSBPL)
        let canonicalCellar = try #require(FencedPathCanonicalizer.resolveCanonical(cellarRoot.path))
        #expect(compiledSBPL.contains("(subpath \"\(canonicalCellar)\")"), "resolved Cellar runtime must appear in compiled SBPL")

        // F5: Production-style spawner (`supportsSimulatedUnfencedOverride == false`) refuses BEFORE claiming single-use approval!
        let helperNoClaim = FakeFencedHelperBridge(profile: baseProfile)
        let prodLikeSpawner = RecordingFencedSpawner(supportsSimulatedUnfencedOverride: false)
        let launcherF5 = FencedAgentLauncher(
            helper: helperNoClaim, spawner: prodLikeSpawner, hostApprovals: hostStore,
            meteredSpend: spendOwner, workspaceCenter: NotificationCenter(), home: fakeHome.path,
            runtimeDirResolver: { _, _ in [] }
        )
        do {
            _ = try await launcherF5.run(FencedAgentJobRequest(
                jobId: "job-sim-unfenced",
                workerKind: .simulatedTestWorker,
                workerBinary: cellarBinary.path,
                workDir: workDir.path,
                network: "none",
                unfencedOverride: FencedAgentUnfencedOverrideApproval(
                    decisionId: "dec-sim-1",
                    actionId: "fence.unfenced-override:job-sim-unfenced",
                    digest: String(repeating: "a", count: 64)
                )
            ))
            Issue.record("expected unfencedSpawnerUnsupported")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .unfencedSpawnerUnsupported)
        }
        #expect(helperNoClaim.claimedDecisions.isEmpty, "unsupported spawner must NEVER consume the owner's single-use claim")
        #expect(prodLikeSpawner.spawnCount == 0)
    }

    @Test("Round 2 P1/P2/P3 regressions: dead-PID crash recovery refuses live/corrupt markers, maintenance auto-derives fenceCode & stores, and singleton launcher preserves active jobs")
    func round2MaintenanceAndProcessRegistryRegressions() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let pidDir = root.appendingPathComponent("fenced-pids", isDirectory: true)
        let workDir = root.appendingPathComponent("work", isDirectory: true)
        let hostStoreFile = root.appendingPathComponent("host-approvals.json")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        // Track live PIDs (with start times), boot time, and worker PGIDs via injectable closures so we
        // deterministically prove live supervisor, live workerPgid (F1), PID reuse (F2), and reboot (F2).
        let stateLock = NSLock()
        var currentStartTimes: [pid_t: FencedWorkerProcessRegistry.ProcessStartTime] = [
            42001: .init(sec: 1000, usec: 10),
            42003: .init(sec: 1000, usec: 30),
            42004: .init(sec: 1000, usec: 40),
        ]
        var currentBoot: Int64 = 9000
        var liveGroups: [pid_t: [pid_t]] = [52003: [52003, 52009]]
        let registry = FencedWorkerProcessRegistry(
            directoryURL: pidDir,
            processStartTime: { pid in
                stateLock.lock()
                defer { stateLock.unlock() }
                return currentStartTimes[pid]
            },
            currentBootTimeSec: {
                stateLock.lock()
                defer { stateLock.unlock() }
                return currentBoot
            },
            groupMembers: { pgid in
                stateLock.lock()
                defer { stateLock.unlock() }
                return liveGroups[pgid] ?? []
            }
        )
        registry.record(jobId: "job-still-live", supervisorPid: 42001)
        registry.record(jobId: "job-dead-crash", supervisorPid: 42002)
        // F1: Supervisor 42003 dies, but workerPgid 52003 still has live members -> MUST stay active!
        registry.record(jobId: "job-live-pgid", supervisorPid: 42003, workerPgid: 52003)
        // F2: Supervisor 42004's PID gets reused with a different start time -> MUST recover as dead!
        registry.record(jobId: "job-reused-pid", supervisorPid: 42004)
        stateLock.lock()
        currentStartTimes.removeValue(forKey: 42003) // supervisor dead, workerPgid 52003 still alive!
        currentStartTimes[42004] = .init(sec: 2000, usec: 99) // PID reused by unrelated process!
        stateLock.unlock()
        // Corrupt .pid file MUST fail closed (treated as alive, never unblocking Undo!)
        let corruptPid = pidDir.appendingPathComponent("job-corrupt.pid")
        try Data("{corrupt".utf8).write(to: corruptPid)

        var baseProfile = FencedSeatbeltProfile(
            fenceVersion: 1,
            jobId: "job-x",
            home: root.path,
            workDir: workDir.path,
            readOnly: [],
            fenceCode: "/opt/invented/repo/tools/fence",
            tool: "none",
            toolHome: nil,
            toolDirs: [],
            runtimeDirs: [],
            protectedNames: FencedSeatbeltCompiler.mandatoryProtectedNames,
            protectedDirs: [],
            network: "none",
            proxyPorts: [],
            denySubprocessExec: false,
            allowedExecBinary: nil
        )
        let fakeHelper = FakeFencedHelperBridge(profile: baseProfile)
        fakeHelper.activeJobIds = ["job-still-live", "job-dead-crash", "job-live-pgid", "job-reused-pid", "job-corrupt"]

        let fullSettings = EngineHelperSettings(
            nodePath: "/opt/invented/bin/node",
            helperPath: "/opt/invented/repo/tca/bridge/dist/helper/main.js",
            logbookPath: root.appendingPathComponent("trace.db").path,
            memory: EngineHelperMemorySettings(
                vaultDir: root.appendingPathComponent("vault").path,
                memoryDbPath: root.appendingPathComponent("memory.db").path
            ),
            fence: EngineHelperFenceSettings(
                decisionsDir: root.appendingPathComponent("decisions").path,
                decisionsStorePath: root.appendingPathComponent("store/ledger.json").path,
                snapshotsDir: root.appendingPathComponent("snapshots").path
            )
        )

        let maintenance = EngineHelperFenceMaintenance(
            helper: fakeHelper,
            currentSettings: { fullSettings },
            supervisorPath: "/opt/invented/bin/ParticipantSupervisor",
            processRegistry: registry,
            interval: .seconds(3600),
            home: root.path
        )

        // P1 + F1 + F2: startMaintenance recovers ONLY `job-dead-crash` and `job-reused-pid`,
        // leaving `job-still-live`, `job-live-pgid` (dead supervisor, live workerPgid!), and `job-corrupt` untouched!
        let recovered1 = await maintenance.startMaintenance()
        #expect(recovered1 == 2)
        let recoveredIds1 = Set(fakeHelper.finishedSnapshots.map(\.jobId))
        #expect(recoveredIds1 == Set(["job-dead-crash", "job-reused-pid"]))
        #expect(fakeHelper.pruneCalls == [30])
        #expect(FileManager.default.fileExists(atPath: pidDir.appendingPathComponent("job-still-live.pid").path))
        #expect(FileManager.default.fileExists(atPath: pidDir.appendingPathComponent("job-live-pgid.pid").path))
        #expect(!FileManager.default.fileExists(atPath: pidDir.appendingPathComponent("job-dead-crash.pid").path))
        #expect(!FileManager.default.fileExists(atPath: pidDir.appendingPathComponent("job-reused-pid.pid").path))

        // F1: Once workerPgid 52003 clears, `job-live-pgid` recovers cleanly!
        stateLock.lock()
        liveGroups[52003] = []
        stateLock.unlock()
        fakeHelper.activeJobIds = ["job-still-live", "job-live-pgid", "job-corrupt"]
        let recovered2 = await maintenance.recoverDeadActiveSnapshots()
        #expect(recovered2 == 1)
        #expect(fakeHelper.finishedSnapshots.last?.jobId == "job-live-pgid")

        // F2: After a host reboot (`bootTimeSec` changes), `job-still-live` recovers cleanly even if PID 42001 exists!
        stateLock.lock()
        currentBoot = 9999
        stateLock.unlock()
        fakeHelper.activeJobIds = ["job-still-live", "job-corrupt"]
        let recovered3 = await maintenance.recoverDeadActiveSnapshots()
        #expect(recovered3 == 1)
        #expect(fakeHelper.finishedSnapshots.last?.jobId == "job-still-live")

        // P3 #1 & #2: makeFencedLauncher auto-derives expectedFenceCode + requiredProtectedStorePaths
        //             AND returns the exact same singleton launcher instance on repeated calls!
        let hostStore = ProviderHostApprovalStore(fileURL: hostStoreFile)
        let spendOwner = MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter())
        let launcher1 = await maintenance.makeFencedLauncher(
            hostApprovals: hostStore,
            meteredSpend: spendOwner,
            workspaceCenter: NotificationCenter()
        )
        let launcher2 = await maintenance.makeFencedLauncher(
            hostApprovals: hostStore,
            meteredSpend: spendOwner,
            workspaceCenter: NotificationCenter()
        )
        #expect(launcher1 != nil)
        #expect(launcher1 === launcher2, "second makeFencedLauncher call must return singleton launcher so active jobs/locks are never orphaned")

        // F6 fail-closed: incomplete fence settings (empty snapshotsDir) MUST return nil!
        let incompleteFenceSettings = EngineHelperSettings(
            nodePath: "/opt/invented/bin/node",
            helperPath: "/opt/invented/repo/tca/bridge/dist/helper/main.js",
            logbookPath: root.appendingPathComponent("trace.db").path,
            fence: EngineHelperFenceSettings(
                decisionsDir: root.appendingPathComponent("decisions").path,
                decisionsStorePath: root.appendingPathComponent("store/ledger.json").path,
                snapshotsDir: ""
            )
        )
        let noFenceMaint = EngineHelperFenceMaintenance(
            helper: fakeHelper,
            currentSettings: { incompleteFenceSettings },
            supervisorPath: "/opt/invented/bin/ParticipantSupervisor",
            home: root.path
        )
        let nilLauncher = await noFenceMaint.makeFencedLauncher(
            hostApprovals: hostStore,
            meteredSpend: spendOwner,
            workspaceCenter: NotificationCenter()
        )
        #expect(nilLauncher == nil)

        // Codex P1 regression: when startMaintenance skips an active job whose prior supervisor
        // is still finishing teardown, deferred follow-up recovery automatically re-checks and
        // recovers it once the supervisor exits — without needing a manual retry or restart!
        let deferredHelper = FakeFencedHelperBridge(profile: baseProfile)
        deferredHelper.activeJobIds = ["job-deferred-exit"]
        stateLock.lock()
        currentBoot = 9000
        currentStartTimes[42099] = .init(sec: 3000, usec: 55)
        stateLock.unlock()
        registry.record(jobId: "job-deferred-exit", supervisorPid: 42099)
        let deferredMaint = EngineHelperFenceMaintenance(
            helper: deferredHelper,
            currentSettings: { fullSettings },
            supervisorPath: "/opt/invented/bin/ParticipantSupervisor",
            processRegistry: registry,
            interval: .seconds(3600),
            deferredRecoveryPollInterval: .milliseconds(25),
            deferredRecoveryMaxAttempts: 20,
            home: root.path
        )
        let immediateRecovered = await deferredMaint.startMaintenance()
        #expect(immediateRecovered == 0, "must skip while prior supervisor 42099 is still alive")
        #expect(deferredHelper.finishedSnapshots.isEmpty)
        // Simulate prior supervisor exiting after 40ms
        try await Task.sleep(for: .milliseconds(40))
        stateLock.lock()
        currentStartTimes.removeValue(forKey: 42099)
        stateLock.unlock()
        // Wait for deferred recovery task to detect death and mark interrupted
        for _ in 0..<20 where deferredHelper.finishedSnapshots.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(deferredHelper.finishedSnapshots.map(\.jobId) == ["job-deferred-exit"])
        #expect(deferredHelper.finishedSnapshots.first?.status == "interrupted")
        await deferredMaint.stopMaintenance()

        // Round 4 F1 + Round 5 F4 live proof: spawn an isolated `/bin/sh -c 'sleep 5; true'`
        // process that forks exactly one child (`sleep 5`), wait briefly for the child to appear,
        // and verify `discoverChildProcessGroup(parentPid: sh.processIdentifier)` finds it via
        // macOS `proc_listchildpids` (count, not bytes!).
        let shProc = Process()
        shProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        shProc.arguments = ["-c", "sleep 5; true"]
        try shProc.run()
        defer {
            if shProc.isRunning {
                shProc.terminate()
                shProc.waitUntilExit()
            }
        }
        var discoveredPgid: pid_t? = nil
        for _ in 0..<40 {
            if let pgid = FencedWorkerProcessRegistry.discoverChildProcessGroup(parentPid: shProc.processIdentifier) {
                discoveredPgid = pgid
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(discoveredPgid != nil && (discoveredPgid ?? 0) > 0, "proc_listchildpids must find the single live child forked by /bin/sh")

        await maintenance.stopMaintenance()
        await noFenceMaint.stopMaintenance()
    }

    @Test("Codex P2 regression: #!/usr/bin/env node CLI resolves narrow interpreter Cellar runtime + narrow PATH through supervisor sanitizer")
    func shebangInterpreterResolutionAndNarrowPathSanitization() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let workDir = root.appendingPathComponent("work", isDirectory: true)
        let expectedFence = root.appendingPathComponent("tools/fence", isDirectory: true)
        let nodeCellarRoot = root.appendingPathComponent("brew/Cellar/node/22.14.0", isDirectory: true)
        let nodeCellarBin = nodeCellarRoot.appendingPathComponent("bin", isDirectory: true)
        let nodeExec = nodeCellarBin.appendingPathComponent("node")
        let brewBin = root.appendingPathComponent("brew/bin", isDirectory: true)
        let nodeLink = brewBin.appendingPathComponent("node")
        let cliCellarRoot = root.appendingPathComponent("brew/Cellar/fakecli/1.0.0", isDirectory: true)
        let cliBin = cliCellarRoot.appendingPathComponent("bin", isDirectory: true)
        let cliExec = cliBin.appendingPathComponent("fakecli")
        let hostStoreFile = root.appendingPathComponent("host-approvals.json")

        for dir in [fakeHome, workDir, expectedFence, nodeCellarBin, brewBin, cliBin] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("#!/bin/sh\necho node-ok\n".utf8).write(to: nodeExec)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nodeExec.path)
        try FileManager.default.createSymbolicLink(atPath: nodeLink.path, withDestinationPath: nodeExec.path)
        try Data("#!/usr/bin/env node\nconsole.log('hi')\n".utf8).write(to: cliExec)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cliExec.path)

        var baseProfile = FencedSeatbeltProfile(
            fenceVersion: 1,
            jobId: "job-interp",
            home: fakeHome.path,
            workDir: workDir.path,
            readOnly: [],
            fenceCode: expectedFence.path,
            tool: "none",
            toolHome: nil,
            toolDirs: [],
            runtimeDirs: [],
            protectedNames: FencedSeatbeltCompiler.mandatoryProtectedNames,
            protectedDirs: (FencedSeatbeltCompiler.mandatoryProtectedHomeSubdirs + FencedSeatbeltCompiler.allToolHomeSubdirs)
                .map { fakeHome.appendingPathComponent($0).path },
            network: "proxy",
            proxyPorts: [18080],
            denySubprocessExec: false,
            allowedExecBinary: nil
        )
        let helper = FakeFencedHelperBridge(profile: baseProfile)
        let spawner = RecordingFencedSpawner()
        let launcher = FencedAgentLauncher(
            helper: helper,
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: hostStoreFile),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: fakeHome.path,
            expectedFenceCode: expectedFence.path
        )

        let outcome = try await launcher.run(
            FencedAgentJobRequest(
                jobId: "job-interp",
                workerKind: .simulatedTestWorker,
                workerBinary: cliExec.path,
                workDir: workDir.path,
                network: "proxy",
                proxyPorts: [18080]
            ),
            inheritedEnvironment: ["PATH=\(brewBin.path):/usr/bin:/bin"]
        )
        #expect(outcome.snapshotStatus == "completed")

        let spec = try #require(spawner.recordedSpecs.first)
        let compiledSBPL = try #require(spec.compiledSBPL)
        let canonicalCliRoot = try #require(FencedPathCanonicalizer.resolveCanonical(cliCellarRoot.path))
        let canonicalNodeRoot = try #require(FencedPathCanonicalizer.resolveCanonical(nodeCellarRoot.path))
        let canonicalNodeBin = try #require(FencedPathCanonicalizer.resolveCanonical(nodeCellarBin.path))

        // Both CLI and resolved Node Cellar roots reach compiled SBPL
        #expect(compiledSBPL.contains("(subpath \"\(canonicalCliRoot)\")"))
        #expect(compiledSBPL.contains("(subpath \"\(canonicalNodeRoot)\")"))

        // Codex P2 regression: symlinked workerBinary + allowedExecBinary with denySubprocessExec: true
        // canonicalizes both consistently so FencedAgentCommandLineRule.isPinned succeeds!
        let cliLink = brewBin.appendingPathComponent("fakecli")
        try FileManager.default.createSymbolicLink(atPath: cliLink.path, withDestinationPath: cliExec.path)
        let lockedOutcome = try await launcher.run(
            FencedAgentJobRequest(
                jobId: "job-locked-symlink",
                workerKind: .simulatedTestWorker,
                workerBinary: cliLink.path,
                workDir: workDir.path,
                network: "proxy",
                proxyPorts: [18080],
                denySubprocessExec: true,
                allowedExecBinary: cliLink.path
            ),
            inheritedEnvironment: ["PATH=\(brewBin.path):/usr/bin:/bin"]
        )
        #expect(lockedOutcome.snapshotStatus == "completed")
        let lockedSBPL = try #require(spawner.recordedSpecs.last?.compiledSBPL)
        let canonicalCliExec = try #require(FencedPathCanonicalizer.resolveCanonical(cliExec.path))
        #expect(lockedSBPL.contains("(literal \"\(canonicalCliExec)\")"))

        // Worker PATH contains narrow Cellar node bin (never broad /opt/homebrew/bin)
        let pathEntry = try #require(spec.environment.first(where: { $0.hasPrefix("PATH=") }))
        #expect(pathEntry == "PATH=\(canonicalNodeBin):/usr/bin:/bin:/usr/sbin:/sbin")

        // Supervisor sanitizer preserves narrow Cellar bin while stripping broad roots, workDir, '.', and ~/.tca
        let dirtyEnv = [
            "TMPDIR=\(workDir.path)",
            "PATH=\(canonicalNodeBin):/opt/homebrew/bin:/usr/local/bin:\(workDir.path):.:\(fakeHome.path)/.tca/bin:/usr/bin:/bin",
        ]
        let sanitized = FencedAgentEnvironmentRule.sanitizeSupervisorEnvironment(dirtyEnv, realHome: fakeHome.path)
        let sanitizedPath = try #require(sanitized.first(where: { $0.hasPrefix("PATH=") }))
        #expect(sanitizedPath == "PATH=\(canonicalNodeBin):/usr/bin:/bin:/usr/sbin:/sbin")

        // Round 3 F3 live proof: when Homebrew node is installed on this Mac, prove that
        // Mach-O dylib resolution collects its transitive Cellar deps AND that real `node`
        // actually starts and runs inside our compiled Seatbelt sandbox!
        let homebrewNode = "/opt/homebrew/bin/node"
        if FileManager.default.isExecutableFile(atPath: homebrewNode),
           FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec") {
            let liveRuntimeDirs = try FencedToolRuntimeResolver.resolveRuntimeDirectories(forBinary: homebrewNode, home: fakeHome.path)
            #expect(liveRuntimeDirs.contains(where: { $0.contains("/Cellar/node") }))
            #expect(!liveRuntimeDirs.contains("/opt/homebrew"), "must never reopen broad /opt/homebrew")
            let liveProfile = FencedSeatbeltProfile(
                fenceVersion: 1,
                jobId: "job-live-node",
                home: fakeHome.path,
                workDir: workDir.path,
                readOnly: [],
                fenceCode: expectedFence.path,
                tool: "none",
                toolHome: nil,
                toolDirs: [],
                runtimeDirs: liveRuntimeDirs,
                protectedNames: FencedSeatbeltCompiler.mandatoryProtectedNames,
                protectedDirs: (FencedSeatbeltCompiler.mandatoryProtectedHomeSubdirs + FencedSeatbeltCompiler.allToolHomeSubdirs)
                    .map { fakeHome.appendingPathComponent($0).path },
                network: "none",
                proxyPorts: [],
                denySubprocessExec: false,
                allowedExecBinary: nil
            )
            let liveSBPL = try FencedSeatbeltCompiler.compile(liveProfile)
            let canonicalHomebrewNode = try #require(FencedPathCanonicalizer.resolveCanonical(homebrewNode))
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            proc.arguments = ["-p", liveSBPL, canonicalHomebrewNode, "-e", "process.stdout.write('fenced-node-ok')"]
            let pipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = errPipe
            try proc.run()
            proc.waitUntilExit()
            let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let errOut = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            #expect(proc.terminationStatus == 0, "Homebrew node must start cleanly inside compiled Seatbelt profile (stderr: \(errOut))")
            #expect(out == "fenced-node-ok")
        }
    }
}
