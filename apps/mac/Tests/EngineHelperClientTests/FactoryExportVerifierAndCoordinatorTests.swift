import CryptoKit
@testable import EngineHelperClient
import Foundation
import ParticipantProcess
import ParticipantSupervisorCore
import Testing

@Suite("FactoryExportVerifier and FactoryJobCoordinator (Join Slice 6)")
struct FactoryExportVerifierAndCoordinatorTests {
    private actor FakeFactoryHelperBridge: FactoryJobHelperBridging {
        var stopCalled = false
        var calls: [String] = []
        var exportPages: [String: EngineHelperFactoryExportFilesReply] = [:]
        var finishOutcomeSeen: EngineHelperFactoryExportOutcome?
        var finishDigestSeen: String?
        var beginReply: EngineHelperFactoryExportBeginReply?
        var finishStatus: EngineHelperFactoryJobStatus = .exported
        var nextReply: EngineHelperFactoryNextReply?
        var recordReplyStatus: EngineHelperFactoryJobStatus = .waitingApproval

        func startJob(jobId: String, expectedRevision: Int, workOrderDigest: String, stagingRoot: String) async throws -> EngineHelperFactoryStartReply {
            calls.append("start:\(jobId)")
            let json = """
            {
              "jobId": "\(jobId)",
              "status": "running",
              "jobRevision": \(expectedRevision + 1),
              "failure": null,
              "recorded": true,
              "runsUpdated": true,
              "reservationReleased": false,
              "cleanupPending": false,
              "coordinationPending": false,
              "ledgerPending": false,
              "decisionId": "dec-start-1",
              "plan": {
                "jobId": "\(jobId)",
                "phase": "build",
                "attempt": 1,
                "planRevision": \(expectedRevision + 1),
                "workOrderDigest": "\(workOrderDigest)",
                "deadlineAt": "2027-01-01T00:00:00.000Z",
                "role": "builder",
                "seat": { "seatName": "claude", "providerId": "claude", "modelId": "claude-sonnet-4-6" },
                "prompt": "build it",
                "test": null,
                "spend": { "providerId": "claude", "chargeableRoute": "subscription", "callCeiling": 1 },
                "fencePlan": {
                  "snapshotId": "fc-0123456789abcdef01234567",
                  "worker": "agent",
                  "tool": "claude",
                  "writable": true,
                  "workDir": null,
                  "readOnly": [],
                  "needsScratchDir": false,
                  "network": "proxy",
                  "denySubprocessExec": false,
                  "requiresProviderHostApproval": false,
                  "requiresMeteredSpendConfirmation": false
                }
              }
            }
            """
            return try JSONDecoder().decode(EngineHelperFactoryStartReply.self, from: Data(json.utf8))
        }

        func nextStep(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryNextReply {
            calls.append("next:\(jobId)")
            if let nextReply { return nextReply }
            let json = """
            {
              "kind": "ended",
              "jobId": "\(jobId)",
              "status": "waiting-approval",
              "jobRevision": \(expectedRevision),
              "failure": null,
              "recorded": true,
              "runsUpdated": true,
              "reservationReleased": true,
              "cleanupPending": false,
              "coordinationPending": false,
              "ledgerPending": false,
              "approval": null
            }
            """
            return try JSONDecoder().decode(EngineHelperFactoryNextReply.self, from: Data(json.utf8))
        }

        func claimPhase(jobId: String, expectedRevision: Int, phase: String, attempt: Int, planRevision: Int, coordinatorPid: Int) async throws -> EngineHelperFactoryPhaseClaimReply {
            calls.append("claim:\(jobId):\(phase):\(attempt)")
            throw EngineHelperError.refused("unexpected-claim")
        }

        func registerWorkers(jobId: String, expectedRevision: Int, phase: String, attempt: Int, planRevision: Int, coordinatorPid: Int, workerPids: [Int]) async throws -> EngineHelperFactoryPhaseClaimReply {
            calls.append("register:\(jobId)")
            throw EngineHelperError.refused("unexpected-register")
        }

        func recordPhase(jobId: String, expectedRevision: Int, phase: String, attempt: Int, status: EngineHelperFactoryPhaseRecordStatus, failureCode: String?, findings: [EngineHelperFactoryFinding]?, disputes: [EngineHelperFactoryDispute]?, testsRun: Int?, testsPassed: Int?, summary: String?) async throws -> EngineHelperFactoryPhaseRecordReply {
            calls.append("record:\(jobId)")
            let json = """
            {
              "jobId": "\(jobId)",
              "status": "\(recordReplyStatus.rawValue)",
              "jobRevision": \(expectedRevision + 1),
              "failure": null,
              "recorded": true,
              "runsUpdated": true,
              "reservationReleased": \(recordReplyStatus != .running),
              "cleanupPending": false,
              "coordinationPending": false,
              "ledgerPending": false,
              "approval": null
            }
            """
            return try JSONDecoder().decode(EngineHelperFactoryPhaseRecordReply.self, from: Data(json.utf8))
        }

        func stopJob(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryTransition {
            stopCalled = true
            calls.append("stop:\(jobId)")
            let json = """
            {
              "jobId": "\(jobId)",
              "status": "stopped",
              "jobRevision": \(expectedRevision + 1),
              "failure": null,
              "recorded": true,
              "runsUpdated": true,
              "reservationReleased": true,
              "cleanupPending": false,
              "coordinationPending": false,
              "ledgerPending": false
            }
            """
            return try JSONDecoder().decode(EngineHelperFactoryTransition.self, from: Data(json.utf8))
        }

        func reconcile() async throws -> EngineHelperFactoryReconcileReply {
            let json = """
            {
              "factory": "ready",
              "reconciled": [],
              "activeJobs": [],
              "problems": [],
              "ledgerPending": [],
              "isLedgerReadable": true,
              "truncated": false
            }
            """
            return try JSONDecoder().decode(EngineHelperFactoryReconcileReply.self, from: Data(json.utf8))
        }

        func setExportReplies(begin: EngineHelperFactoryExportBeginReply,
                              pages: [String: EngineHelperFactoryExportFilesReply] = [:],
                              finishStatus: EngineHelperFactoryJobStatus = .exported) {
            self.beginReply = begin
            self.exportPages = pages
            self.finishStatus = finishStatus
        }

        func beginExport(jobId: String, expectedRevision: Int, decisionId: String) async throws -> EngineHelperFactoryExportBeginReply {
            calls.append("export-begin:\(jobId)")
            return try #require(beginReply)
        }

        func getExportFiles(jobId: String, afterCursor: String?, limit: Int?) async throws -> EngineHelperFactoryExportFilesReply {
            calls.append("export-files:\(afterCursor ?? "nil")")
            return try #require(exportPages[afterCursor ?? ""])
        }

        func finishExport(jobId: String, expectedRevision: Int, exportAttemptId: String, claimId: String, outcome: EngineHelperFactoryExportOutcome, destinationManifestDigest: String?) async throws -> EngineHelperFactoryExportFinishReply {
            calls.append("export-finish:\(outcome.rawValue)")
            finishOutcomeSeen = outcome
            finishDigestSeen = destinationManifestDigest
            let json = """
            {
              "jobId": "\(jobId)",
              "status": "\(finishStatus.rawValue)",
              "jobRevision": \(expectedRevision + 1),
              "failure": null,
              "recorded": true,
              "runsUpdated": true,
              "reservationReleased": true,
              "cleanupPending": false,
              "coordinationPending": false,
              "ledgerPending": false,
              "ledgerOutcome": "\(outcome.rawValue)",
              "approval": null
            }
            """
            return try JSONDecoder().decode(EngineHelperFactoryExportFinishReply.self, from: Data(json.utf8))
        }
    }

    private func makeExportBeginReply(jobId: String,
                                      tempPath: String,
                                      destPath: String,
                                      digest: String,
                                      fileCount: Int,
                                      files: [[String: Any]],
                                      truncated: Bool,
                                      nextCursor: String?) throws -> EngineHelperFactoryExportBeginReply {
        var obj: [String: Any] = [
            "jobId": jobId,
            "status": "exporting",
            "jobRevision": 5,
            "failure": NSNull(),
            "recorded": true,
            "runsUpdated": true,
            "reservationReleased": false,
            "cleanupPending": false,
            "coordinationPending": false,
            "ledgerPending": false,
            "exportAttemptId": "exp-1",
            "claimId": "claim-1",
            "manifestDigest": digest,
            "tempPath": tempPath,
            "destinationPath": destPath,
            "fileCount": fileCount,
            "files": files,
            "filesTruncated": truncated,
            "nextFileCursor": nextCursor ?? NSNull(),
        ]
        _ = obj.removeValue(forKey: "unused")
        let data = try JSONSerialization.data(withJSONObject: obj)
        return try JSONDecoder().decode(EngineHelperFactoryExportBeginReply.self, from: data)
    }

    @Test("computeManifestDigest matches CONVO-CORE diff.ts golden vector regardless of input order")
    func manifestDigestGoldenVector() {
        let e1 = FactoryManifestEntry(path: "d", kind: .dir)
        let e2 = FactoryManifestEntry(path: "d/f", kind: .file, mode: 0o644, size: 1, sha256: String(repeating: "a", count: 64))
        let forward = FactoryExportVerifier.computeManifestDigest(entries: [e1, e2])
        let reversed = FactoryExportVerifier.computeManifestDigest(entries: [e2, e1])
        #expect(forward == reversed)
        #expect(forward.count == 64)

        var hasher = SHA256()
        hasher.update(data: Data("convo-core.factory.manifest.v1\0".utf8))
        hasher.update(data: Data("dir\0\0\0\0d\0".utf8))
        hasher.update(data: Data("file\0644\01\0\(String(repeating: "a", count: 64))\0d/f\0".utf8))
        let expected = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        #expect(forward == expected)
        // Reference digest computed directly by CONVO-CORE/tca/bridge/src/factory/diff.ts:computeManifestDigest.
        #expect(forward == "ce91a119e4f7ba1bede0ebc9244556d757f917dafd085f16c240e9464bab6d6e")

        func sha(_ text: String) -> String {
            SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let multi: [FactoryManifestEntry] = [
            FactoryManifestEntry(path: "sub/run.sh", kind: .file, mode: 0o755, size: 12, sha256: sha("#!/bin/sh\nok")),
            FactoryManifestEntry(path: "link-to-alpha", kind: .symlink, target: "alpha.txt"),
            FactoryManifestEntry(path: "empty-dir", kind: .dir),
            FactoryManifestEntry(path: "alpha.txt", kind: .file, mode: 0o644, size: 5, sha256: sha("hello")),
            FactoryManifestEntry(path: "sub", kind: .dir),
        ]
        #expect(FactoryExportVerifier.computeManifestDigest(entries: multi)
                == "8d32ec7d0ef68e5bd0222f8f927e62faa8082452f1facc01c9d23ccbaa7d9cba")
    }

    @Test("readReleaseTree on-disk multi-type fixture matches CONVO-CORE diff.js digest, fileCount, and totalBytes")
    func readReleaseTreeOnDiskParity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fev-parity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("empty-dir"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let alpha = dir.appendingPathComponent("alpha.txt")
        try "hello".write(to: alpha, atomically: true, encoding: .utf8)
        #expect(chmod(alpha.path, 0o644) == 0)

        let runSh = dir.appendingPathComponent("sub/run.sh")
        try "#!/bin/sh\nok".write(to: runSh, atomically: true, encoding: .utf8)
        #expect(chmod(runSh.path, 0o755) == 0)

        try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent("link-to-alpha").path, withDestinationPath: "alpha.txt")
        try "finder-junk".write(to: dir.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)

        let inv = try FactoryExportVerifier.readReleaseTree(at: dir.path)
        // Exact values verified against real CONVO-CORE diff.js computeCandidateDiff.
        #expect(inv.manifestDigest == "8d32ec7d0ef68e5bd0222f8f927e62faa8082452f1facc01c9d23ccbaa7d9cba")
        #expect(inv.fileCount == 2)
        #expect(inv.totalBytes == 17)
    }

    @Test("readReleaseTree works under symlinked /tmp ancestor, refuses root symlink, dotfiles (.pem), alias collisions, hardlink escape, and escaping symlinks; allows empty tree")
    func readReleaseTreeSecurityChecks() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fev-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        // Empty tree is permitted (matches diff.ts:readTree).
        let emptyDir = base.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        let emptyInv = try FactoryExportVerifier.readReleaseTree(at: emptyDir.path)
        #expect(emptyInv.fileCount == 0)

        // Root symlink refused.
        let rootLink = base.appendingPathComponent("root-link")
        try FileManager.default.createSymbolicLink(atPath: rootLink.path, withDestinationPath: emptyDir.path)
        #expect(throws: FactoryExportVerifierError.self) {
            _ = try FactoryExportVerifier.readReleaseTree(at: rootLink.path)
        }

        // Dotfile secret `.pem` refused (matches profile.mjs *.pem).
        let dotPemDir = base.appendingPathComponent("dot-pem", isDirectory: true)
        try FileManager.default.createDirectory(at: dotPemDir, withIntermediateDirectories: true)
        try "secret".write(to: dotPemDir.appendingPathComponent(".pem"), atomically: true, encoding: .utf8)
        #expect(throws: FactoryExportVerifierError.self) {
            _ = try FactoryExportVerifier.readReleaseTree(at: dotPemDir.path)
        }

        // Escaping relative symlink refused.
        let escapeDir = base.appendingPathComponent("escape", isDirectory: true)
        try FileManager.default.createDirectory(at: escapeDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: escapeDir.appendingPathComponent("out").path, withDestinationPath: "../empty")
        #expect(throws: FactoryExportVerifierError.self) {
            _ = try FactoryExportVerifier.readReleaseTree(at: escapeDir.path)
        }

        // Hardlink pointing outside release tree refused.
        let outsideFile = base.appendingPathComponent("outside.txt")
        try "outside".write(to: outsideFile, atomically: true, encoding: .utf8)
        let hardlinkDir = base.appendingPathComponent("hardlink", isDirectory: true)
        try FileManager.default.createDirectory(at: hardlinkDir, withIntermediateDirectories: true)
        #expect(link(outsideFile.path, hardlinkDir.appendingPathComponent("hl.txt").path) == 0)
        #expect(throws: FactoryExportVerifierError.self) {
            _ = try FactoryExportVerifier.readReleaseTree(at: hardlinkDir.path)
        }

        // Clean tree via `/tmp` symlink ancestor (with .DS_Store skipped and valid internal symlink).
        let cleanDir = base.appendingPathComponent("clean", isDirectory: true)
        try FileManager.default.createDirectory(at: cleanDir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try "hello".write(to: cleanDir.appendingPathComponent("sub/a.txt"), atomically: true, encoding: .utf8)
        try "junk".write(to: cleanDir.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: cleanDir.appendingPathComponent("link").path, withDestinationPath: "sub/a.txt")
        let cleanInv = try FactoryExportVerifier.readReleaseTree(at: cleanDir.path)
        #expect(cleanInv.fileCount == 1)
        #expect(cleanInv.entries.contains { $0.path == "link" && $0.kind == .symlink })
        #expect(!cleanInv.entries.contains { $0.path == ".DS_Store" })
    }

    @Test("publishAtomicRelease succeeds with RENAME_EXCL and refuses existing destination or digest mismatch")
    func publishAtomicReleaseBehavior() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fev-pub-\(UUID().uuidString)", isDirectory: true)
        let tempDir = base.appendingPathComponent(".releases-export-1", isDirectory: true)
        let releasesDir = base.appendingPathComponent("releases", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: releasesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        try "ok".write(to: tempDir.appendingPathComponent("app.txt"), atomically: true, encoding: .utf8)
        let inv = try FactoryExportVerifier.readReleaseTree(at: tempDir.path)
        let dest = releasesDir.appendingPathComponent("job-1").path

        #expect(throws: FactoryExportVerifierError.self) {
            _ = try FactoryExportVerifier.publishAtomicRelease(
                tempPath: tempDir.path,
                destinationPath: dest,
                expectedManifestDigest: String(repeating: "0", count: 64)
            )
        }

        let published = try FactoryExportVerifier.publishAtomicRelease(
            tempPath: tempDir.path,
            destinationPath: dest,
            expectedManifestDigest: inv.manifestDigest
        )
        #expect(published.manifestDigest == inv.manifestDigest)
        #expect(FileManager.default.fileExists(atPath: (dest as NSString).appendingPathComponent("app.txt")))

        // Existing destination refused cleanly.
        let tempDir2 = base.appendingPathComponent(".releases-export-2", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir2, withIntermediateDirectories: true)
        try "ok".write(to: tempDir2.appendingPathComponent("app.txt"), atomically: true, encoding: .utf8)
        #expect(throws: FactoryExportVerifierError.destinationExists(dest)) {
            _ = try FactoryExportVerifier.publishAtomicRelease(
                tempPath: tempDir2.path,
                destinationPath: dest,
                expectedManifestDigest: inv.manifestDigest
            )
        }
    }

    @Test("FactoryJobCoordinator enforces single active job, releases on end, revokes spend on stopBuild, and settles exports across all 3 outcomes")
    func coordinatorLifecycleAndExportSettlement() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = FakeFactoryHelperBridge()
        let spend = FactoryPhaseSpendRegistry()
        _ = await spend.register(FactoryPhaseSpendAuthorization(
            authorizationId: "auth-1", jobId: "job-1", phase: "build", attempt: 1,
            providerId: "claude", chargeableRoute: "subscription", callCeiling: 1
        ))
        let coordinator = FactoryJobCoordinator(
            helper: helper,
            spendRegistry: spend,
            fencedLauncherProvider: { nil },
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )

        _ = try await coordinator.startAndRunSinglePhase(jobId: "job-1", expectedRevision: 1, workOrderDigest: String(repeating: "a", count: 64))
        #expect(await coordinator.currentActiveJobId == "job-1")
        do {
            _ = try await coordinator.startAndRunSinglePhase(jobId: "job-2", expectedRevision: 1, workOrderDigest: String(repeating: "b", count: 64))
            Issue.record("Expected jobAlreadyActive")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .jobAlreadyActive("job-1"))
        }

        // Stop revokes spend before calling helper.stopJob and clears active slot.
        _ = try await coordinator.stopBuild(jobId: "job-1", expectedRevision: 2)
        #expect(await coordinator.currentActiveJobId == nil)
        #expect(await helper.stopCalled)
        do {
            try await spend.consume(
                FactoryPhaseSpendAuthorization(
                    authorizationId: "auth-1", jobId: "job-1", phase: "build", attempt: 1,
                    providerId: "claude", chargeableRoute: "subscription", callCeiling: 1
                ),
                providerId: "claude", chargeableRoute: "subscription"
            )
            Issue.record("Expected revoked authorization")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .factoryPhaseSpendNotAuthorized)
        }

        // nextStep(.ended) clears active job slot.
        _ = try await coordinator.startAndRunSinglePhase(jobId: "job-3", expectedRevision: 1, workOrderDigest: String(repeating: "c", count: 64))
        _ = try await coordinator.nextStep(jobId: "job-3", expectedRevision: 2)
        #expect(await coordinator.currentActiveJobId == nil)

        // Export pagination + exported outcome.
        let tempDir = base.appendingPathComponent(".releases-export-ok", isDirectory: true)
        let releasesDir = base.appendingPathComponent("releases", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: releasesDir, withIntermediateDirectories: true)
        try "1".write(to: tempDir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "2".write(to: tempDir.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        let inv = try FactoryExportVerifier.readReleaseTree(at: tempDir.path)
        let files = inv.entries.filter { $0.kind == .file }.map { e -> [String: Any] in
            ["path": e.path, "size": Int(e.size ?? 0), "sha256": e.sha256 ?? "", "mode": e.mode ?? 0o644]
        }
        let beginOK = try makeExportBeginReply(
            jobId: "job-exp", tempPath: tempDir.path,
            destPath: releasesDir.appendingPathComponent("job-exp").path,
            digest: inv.manifestDigest, fileCount: 2, files: [files[0]], truncated: true, nextCursor: "c1"
        )
        let page2 = try JSONDecoder().decode(EngineHelperFactoryExportFilesReply.self, from: JSONSerialization.data(withJSONObject: [
            "surface": "native", "include": "export-files", "jobId": "job-exp", "jobRevision": 5,
            "exportAttemptId": "exp-1", "manifestDigest": inv.manifestDigest,
            "tempPath": tempDir.path, "destinationPath": releasesDir.appendingPathComponent("job-exp").path,
            "fileCount": 2, "files": [files[1]], "filesTruncated": false, "nextFileCursor": NSNull(),
        ]))
        await helper.setExportReplies(begin: beginOK, pages: ["c1": page2], finishStatus: .exported)
        let settledOK = try await coordinator.exportRelease(jobId: "job-exp", expectedRevision: 4, decisionId: "dec-exp-1")
        if case .exported = settledOK { } else { Issue.record("Expected .exported, got \(settledOK)") }
        #expect(await helper.finishOutcomeSeen == .done)

        // Duplicate cursor settles `.failed` and maps `.waitingApproval`.
        let beginCycle = try makeExportBeginReply(
            jobId: "job-cyc", tempPath: tempDir.path,
            destPath: releasesDir.appendingPathComponent("job-cyc").path,
            digest: inv.manifestDigest, fileCount: 2, files: [files[0]], truncated: true, nextCursor: "loop"
        )
        let pageLoop = try JSONDecoder().decode(EngineHelperFactoryExportFilesReply.self, from: JSONSerialization.data(withJSONObject: [
            "surface": "native", "include": "export-files", "jobId": "job-cyc", "jobRevision": 5,
            "exportAttemptId": "exp-1", "manifestDigest": inv.manifestDigest,
            "tempPath": tempDir.path, "destinationPath": releasesDir.appendingPathComponent("job-cyc").path,
            "fileCount": 2, "files": [files[1]], "filesTruncated": true, "nextFileCursor": "loop",
        ]))
        await helper.setExportReplies(begin: beginCycle, pages: ["loop": pageLoop], finishStatus: .waitingApproval)
        let settledWait = try await coordinator.exportRelease(jobId: "job-cyc", expectedRevision: 4, decisionId: "dec-exp-2")
        if case .waitingApproval = settledWait { } else { Issue.record("Expected .waitingApproval, got \(settledWait)") }
        #expect(await helper.finishOutcomeSeen == .failed)

        // Unknown settlement clears active job slot and reports `.unknown`.
        let beginBadCount = try makeExportBeginReply(
            jobId: "job-unk", tempPath: tempDir.path,
            destPath: releasesDir.appendingPathComponent("job-unk").path,
            digest: inv.manifestDigest, fileCount: 2, files: [files[0]], truncated: false, nextCursor: nil
        )
        await helper.setExportReplies(begin: beginBadCount, pages: [:], finishStatus: .unknown)
        let settledUnknown = try await coordinator.exportRelease(jobId: "job-unk", expectedRevision: 4, decisionId: "dec-exp-3")
        if case .unknown = settledUnknown { } else { Issue.record("Expected .unknown, got \(settledUnknown)") }
        #expect(await helper.finishOutcomeSeen == .failed)
        #expect(await coordinator.currentActiveJobId == nil)
    }

    @Test("EngineHelperFactoryAuthorization.chargeableRoute rejects unknown strings")
    func chargeableRouteEnumIsStrict() {
        let badJSON = Data("""
        {
          "authorizationId": "a1",
          "jobId": "j1",
          "phase": "build",
          "attempt": 1,
          "providerId": "claude",
          "chargeableRoute": "free-tier",
          "callCeiling": 1,
          "consumedAt": "2026-12-19T00:00:00.000Z"
        }
        """.utf8)
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(EngineHelperFactoryAuthorization.self, from: badJSON)
        }
    }

    // MARK: - Review 1 Regression Tests (Codex F2-F8, Claude F1-F5, F8)

    private final class MockRunningHandle: FencedAgentRunningHandle, @unchecked Sendable {
        let supervisorPid: pid_t? = nil
        private let lock = NSLock()
        private var pgidHandler: (@Sendable (pid_t) -> Void)?
        private var exitCont: CheckedContinuation<FencedAgentRunExit, Never>?
        private var exited = false
        private let emitPgidOnStart: pid_t?
        private let waitForCancel: Bool
        private let stdoutOnCancel: Data
        private(set) var terminateCalled = false
        var onTerminate: (@Sendable () -> Void)?

        init(emitPgidOnStart: pid_t? = nil, waitForCancel: Bool = false, stdoutOnCancel: Data = Data()) {
            self.emitPgidOnStart = emitPgidOnStart
            self.waitForCancel = waitForCancel
            self.stdoutOnCancel = stdoutOnCancel
        }

        func setOnWorkerProcessGroup(_ handler: (@Sendable (pid_t) -> Void)?) {
            lock.withLock { pgidHandler = handler }
            if let pgid = emitPgidOnStart {
                handler?(pgid)
            }
        }

        func waitForExit() async -> FencedAgentRunExit {
            if !waitForCancel {
                return FencedAgentRunExit(cleanExit: true, groupCleared: true, stdout: Data("ok".utf8), stdoutLimitReached: false)
            }
            return await withCheckedContinuation { cont in
                let already = lock.withLock { () -> Bool in
                    if exited { return true }
                    exitCont = cont
                    return false
                }
                if already {
                    cont.resume(returning: FencedAgentRunExit(cleanExit: false, groupCleared: true, stdout: stdoutOnCancel, stdoutLimitReached: false))
                }
            }
        }

        func terminateGroup() async -> Bool {
            let cont = lock.withLock { () -> CheckedContinuation<FencedAgentRunExit, Never>? in
                terminateCalled = true
                exited = true
                let c = exitCont
                exitCont = nil
                return c
            }
            onTerminate?()
            cont?.resume(returning: FencedAgentRunExit(cleanExit: false, groupCleared: true, stdout: stdoutOnCancel, stdoutLimitReached: false))
            return true
        }
    }

    private actor RecordingSpawner: FencedAgentSpawning {
        private(set) var specs: [FencedAgentSpawnSpec] = []
        private(set) var handles: [MockRunningHandle] = []
        var emitPgid: pid_t?
        var waitForCancel = false
        var stdoutOnCancel = Data()
        var throwOnSpawn: Error?
        private var spawnEnteredCont: CheckedContinuation<Void, Never>?

        func configure(emitPgid: pid_t? = nil, waitForCancel: Bool = false, stdoutOnCancel: Data = Data(), throwOnSpawn: Error? = nil) {
            self.emitPgid = emitPgid
            self.waitForCancel = waitForCancel
            self.stdoutOnCancel = stdoutOnCancel
            self.throwOnSpawn = throwOnSpawn
        }

        func waitForSpawnCount(_ target: Int) async {
            while specs.count < target {
                await withCheckedContinuation { spawnEnteredCont = $0 }
            }
        }

        func spawn(_ spec: FencedAgentSpawnSpec) async throws -> any FencedAgentRunningHandle {
            specs.append(spec)
            spawnEnteredCont?.resume()
            spawnEnteredCont = nil
            if let error = throwOnSpawn {
                throw error
            }
            let handle = MockRunningHandle(emitPgidOnStart: emitPgid, waitForCancel: waitForCancel, stdoutOnCancel: stdoutOnCancel)
            handles.append(handle)
            return handle
        }

        var didTerminateAny: Bool {
            handles.contains { $0.terminateCalled }
        }
    }

    private actor StubFenceHelper: FencedAgentHelperBridging {
        let protectedDirs: [String]
        private var holdPlan = false
        private var planEntered = false
        private var planEnteredCont: CheckedContinuation<Void, Never>?
        private var planReleaseCont: CheckedContinuation<Void, Never>?

        init(protectedDirs: [String] = []) { self.protectedDirs = protectedDirs }

        func setHoldPlan(_ hold: Bool) {
            holdPlan = hold
            planEntered = false
        }

        func waitPlanEntered() async {
            if planEntered { return }
            await withCheckedContinuation { planEnteredCont = $0 }
        }

        func releasePlan() {
            planReleaseCont?.resume()
            planReleaseCont = nil
        }

        func claimDecision(decisionId: String, actionId: String, digest: String) async throws -> String { "c1" }
        func finishDecision(decisionId: String, claimId: String, outcome: String) async throws {}
        func askDecision(decisionId: String, actionId: String, description: String, details: EngineHelperDecisionAskDetails) async throws -> EngineHelperDecisionAskReply {
            throw FencedAgentLaunchError.profilePlanFailed("unused")
        }
        func decisionsInbox(limit: Int?, afterCursor: String?) async throws -> EngineHelperDecisionsInbox {
            throw FencedAgentLaunchError.profilePlanFailed("unused")
        }
        func decisionStatus(decisionId: String) async throws -> EngineHelperDecisionStatusReply {
            throw FencedAgentLaunchError.profilePlanFailed("unused")
        }
        func createSnapshot(jobId: String, workDir: String) async throws {}
        func finishSnapshot(jobId: String, status: String) async throws {}
        func listActiveSnapshotJobIds() async throws -> [String] { [] }
        func pruneSnapshots(retentionDays: Int) async throws -> Int { 0 }
        func planProfile(jobId: String, workDir: String, readOnly: [String], tool: String, toolHome: String?, network: String, proxyPorts: [Int], denySubprocessExec: Bool, allowedExecBinary: String?, runtimeDirs: [String]) async throws -> FencedSeatbeltProfile {
            if holdPlan {
                planEntered = true
                planEnteredCont?.resume()
                planEnteredCont = nil
                await withCheckedContinuation { cont in
                    planReleaseCont = cont
                }
            }
            let home = "/Users/invented-home"
            let requiredDirs = (FencedSeatbeltCompiler.mandatoryProtectedHomeSubdirs + FencedSeatbeltCompiler.allToolHomeSubdirs)
                .map { "\(home)/\($0)" }
            return FencedSeatbeltProfile(
                fenceVersion: 1,
                jobId: jobId,
                home: home,
                workDir: workDir,
                readOnly: readOnly,
                fenceCode: "/tmp/invented/tools/fence",
                tool: tool,
                toolHome: toolHome,
                runtimeDirs: runtimeDirs,
                protectedNames: FencedSeatbeltCompiler.mandatoryProtectedNames,
                protectedDirs: requiredDirs + protectedDirs,
                network: network,
                proxyPorts: proxyPorts,
                denySubprocessExec: denySubprocessExec,
                allowedExecBinary: allowedExecBinary
            )
        }
    }

    private actor ControllableFactoryHelper: FactoryJobHelperBridging {
        var claimReply: EngineHelperFactoryPhaseClaimReply?
        var holdClaim = false
        var enforceRevisions = false
        var jobRevisions: [String: Int] = [:]
        var jobStatuses: [String: EngineHelperFactoryJobStatus] = [:]
        var recordReplyStatus: EngineHelperFactoryJobStatus = .failed
        var holdStart = false
        private var startEntered = false
        private var startEnteredCont: CheckedContinuation<Void, Never>?
        private var startReleaseCont: CheckedContinuation<Void, Never>?
        var holdRecord = false
        private var recordEntered = false
        private var recordEnteredCont: CheckedContinuation<Void, Never>?
        private var recordReleaseCont: CheckedContinuation<Void, Never>?
        private var claimEntered = false
        private var claimEnteredCont: CheckedContinuation<Void, Never>?
        private var claimReleaseCont: CheckedContinuation<EngineHelperFactoryPhaseClaimReply, Error>?
        var refuseRegister = false
        var stopCalls: [(String, Int)] = []
        var recordCalls: [(status: EngineHelperFactoryPhaseRecordStatus, failure: String?)] = []

        func setEnforceRevisions(_ enforce: Bool) { enforceRevisions = enforce }
        func setRecordReplyStatus(_ status: EngineHelperFactoryJobStatus) { recordReplyStatus = status }
        func setHoldStart(_ hold: Bool) { holdStart = hold; startEntered = false }
        func setHoldRecord(_ hold: Bool) { holdRecord = hold; recordEntered = false }

        func waitStartEntered() async {
            if startEntered { return }
            await withCheckedContinuation { startEnteredCont = $0 }
        }

        func releaseStart() {
            startReleaseCont?.resume()
            startReleaseCont = nil
        }

        func status(for jobId: String) -> EngineHelperFactoryJobStatus? { jobStatuses[jobId] }

        func waitRecordEntered() async {
            if recordEntered { return }
            await withCheckedContinuation { recordEnteredCont = $0 }
        }

        func releaseRecord() {
            recordReleaseCont?.resume()
            recordReleaseCont = nil
        }

        func currentRevision(for jobId: String) -> Int? { jobRevisions[jobId] }

        func setClaim(_ reply: EngineHelperFactoryPhaseClaimReply, hold: Bool = false) {
            claimReply = reply
            holdClaim = hold
            claimEntered = false
        }

        func setRefuseRegister(_ refuse: Bool) { refuseRegister = refuse }

        func waitClaimEntered() async {
            if claimEntered { return }
            await withCheckedContinuation { claimEnteredCont = $0 }
        }

        func releaseClaim() {
            guard let reply = claimReply else { return }
            claimReleaseCont?.resume(returning: reply)
            claimReleaseCont = nil
        }

        func startJob(jobId: String, expectedRevision: Int, workOrderDigest: String, stagingRoot: String) async throws -> EngineHelperFactoryStartReply {
            let nextRev = expectedRevision + 1
            if enforceRevisions {
                jobRevisions[jobId] = nextRev
            }
            jobStatuses[jobId] = .running
            if holdStart {
                startEntered = true
                startEnteredCont?.resume()
                startEnteredCont = nil
                await withCheckedContinuation { cont in
                    startReleaseCont = cont
                }
            }
            let json = """
            {
              "jobId": "\(jobId)",
              "status": "running",
              "jobRevision": \(nextRev),
              "failure": null,
              "recorded": true,
              "runsUpdated": true,
              "reservationReleased": false,
              "cleanupPending": false,
              "coordinationPending": false,
              "ledgerPending": false,
              "decisionId": "dec-start-1",
              "plan": {
                "jobId": "\(jobId)",
                "phase": "review_1",
                "attempt": 1,
                "planRevision": \(nextRev),
                "workOrderDigest": "\(workOrderDigest)",
                "deadlineAt": "2030-01-01T00:00:00.000Z",
                "role": "checker",
                "seat": { "seatName": "codex", "providerId": "codex", "modelId": "test-model" },
                "prompt": "check it",
                "test": null,
                "spend": { "providerId": "codex", "chargeableRoute": "none", "callCeiling": 1 },
                "fencePlan": {
                  "snapshotId": "\(FencedAgentLauncher.factorySnapshotId(jobId: jobId, phase: "review_1", attempt: 1))",
                  "worker": "agent",
                  "tool": "codex",
                  "writable": false,
                  "workDir": null,
                  "readOnly": [],
                  "needsScratchDir": true,
                  "network": "none",
                  "denySubprocessExec": true,
                  "requiresProviderHostApproval": false,
                  "requiresMeteredSpendConfirmation": false
                }
              }
            }
            """
            return try JSONDecoder().decode(EngineHelperFactoryStartReply.self, from: Data(json.utf8))
        }
        func nextStep(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryNextReply {
            let rev = jobRevisions[jobId] ?? expectedRevision
            let json = """
            {
              "kind": "phase",
              "jobId": "\(jobId)",
              "jobRevision": \(rev),
              "plan": {
                "jobId": "\(jobId)",
                "phase": "review_1",
                "attempt": 1,
                "planRevision": \(rev),
                "workOrderDigest": "\(String(repeating: "a", count: 64))",
                "deadlineAt": "2030-01-01T00:00:00.000Z",
                "role": "checker",
                "seat": { "seatName": "codex", "providerId": "codex", "modelId": "test-model" },
                "prompt": "check it",
                "test": null,
                "spend": { "providerId": "codex", "chargeableRoute": "none", "callCeiling": 1 },
                "fencePlan": {
                  "snapshotId": "\(FencedAgentLauncher.factorySnapshotId(jobId: jobId, phase: "review_1", attempt: 1))",
                  "worker": "agent",
                  "tool": "codex",
                  "writable": false,
                  "workDir": null,
                  "readOnly": [],
                  "needsScratchDir": true,
                  "network": "none",
                  "denySubprocessExec": true,
                  "requiresProviderHostApproval": false,
                  "requiresMeteredSpendConfirmation": false
                }
              }
            }
            """
            return try JSONDecoder().decode(EngineHelperFactoryNextReply.self, from: Data(json.utf8))
        }
        func claimPhase(jobId: String, expectedRevision: Int, phase: String, attempt: Int, planRevision: Int, coordinatorPid: Int) async throws -> EngineHelperFactoryPhaseClaimReply {
            if enforceRevisions {
                guard jobRevisions[jobId] == expectedRevision else {
                    throw EngineHelperV5Error.refused(reason: "revision-conflict", operation: "factory.phase.claim", details: nil)
                }
                jobRevisions[jobId] = expectedRevision + 1
            }
            if holdClaim {
                claimEntered = true
                claimEnteredCont?.resume()
                claimEnteredCont = nil
                return try await withCheckedThrowingContinuation { cont in
                    claimReleaseCont = cont
                }
            }
            return try #require(claimReply)
        }
        func registerWorkers(jobId: String, expectedRevision: Int, phase: String, attempt: Int, planRevision: Int, coordinatorPid: Int, workerPids: [Int]) async throws -> EngineHelperFactoryPhaseClaimReply {
            if refuseRegister {
                throw EngineHelperV5Error.refused(reason: "worker-registration-refused", operation: "factory.phase.claim", details: nil)
            }
            return try #require(claimReply)
        }
        func recordPhase(jobId: String, expectedRevision: Int, phase: String, attempt: Int, status: EngineHelperFactoryPhaseRecordStatus, failureCode: String?, findings: [EngineHelperFactoryFinding]?, disputes: [EngineHelperFactoryDispute]?, testsRun: Int?, testsPassed: Int?, summary: String?) async throws -> EngineHelperFactoryPhaseRecordReply {
            // Mirror CONVO-CORE/tca/bridge/src/factory/planner.ts:2395.
            let validStepFailures: Set<String> = ["provider-unavailable", "budget-exceeded", "step-failed"]
            if let failureCode, (status != .fail || !validStepFailures.contains(failureCode)) {
                throw EngineHelperV5Error.refused(reason: "invalid-payload", operation: "factory.phase.record", details: nil)
            }
            if enforceRevisions {
                guard jobRevisions[jobId] == expectedRevision else {
                    throw EngineHelperV5Error.refused(reason: "revision-conflict", operation: "factory.phase.record", details: nil)
                }
            }
            recordCalls.append((status: status, failure: failureCode))
            if enforceRevisions {
                jobRevisions[jobId] = expectedRevision + 1
            }
            // Mirror CONVO-CORE/tca/bridge/src/factory/planner.ts:1451: unknown settles as terminal `unknown`.
            // Commit state BEFORE delaying the reply so a held record cannot overwrite a later completed Stop.
            let resultingStatus: EngineHelperFactoryJobStatus = (status == .unknown) ? .unknown : recordReplyStatus
            jobStatuses[jobId] = resultingStatus
            if holdRecord {
                recordEntered = true
                recordEnteredCont?.resume()
                recordEnteredCont = nil
                await withCheckedContinuation { cont in
                    recordReleaseCont = cont
                }
            }
            let json = """
            {"jobId":"\(jobId)","status":"\(resultingStatus.rawValue)","jobRevision":\(expectedRevision + 1),"failure":null,"recorded":true,"runsUpdated":true,"reservationReleased":\(resultingStatus != .running),"cleanupPending":false,"coordinationPending":false,"ledgerPending":false,"approval":null}
            """
            return try JSONDecoder().decode(EngineHelperFactoryPhaseRecordReply.self, from: Data(json.utf8))
        }
        func stopJob(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryTransition {
            stopCalls.append((jobId, expectedRevision))
            if enforceRevisions {
                // Mirror CONVO-CORE/tca/bridge/src/factory/planner.ts:1585-1595.
                let currentRev = jobRevisions[jobId] ?? 0
                let currentStatus = jobStatuses[jobId]
                if currentStatus == .stopped && expectedRevision == currentRev - 1 {
                    let json = """
                    {"jobId":"\(jobId)","status":"stopped","jobRevision":\(currentRev),"failure":null,"recorded":false,"runsUpdated":true,"reservationReleased":true,"cleanupPending":false,"coordinationPending":false,"ledgerPending":false}
                    """
                    return try JSONDecoder().decode(EngineHelperFactoryTransition.self, from: Data(json.utf8))
                }
                guard currentRev == expectedRevision else {
                    throw EngineHelperV5Error.refused(reason: "revision-conflict", operation: "factory.stop", details: nil)
                }
                if currentStatus == .stopped {
                    let json = """
                    {"jobId":"\(jobId)","status":"stopped","jobRevision":\(currentRev),"failure":null,"recorded":false,"runsUpdated":true,"reservationReleased":true,"cleanupPending":false,"coordinationPending":false,"ledgerPending":false}
                    """
                    return try JSONDecoder().decode(EngineHelperFactoryTransition.self, from: Data(json.utf8))
                }
                if let currentStatus, currentStatus != .running && currentStatus != .stopping {
                    throw EngineHelperV5Error.refused(reason: "invalid-transition", operation: "factory.stop", details: nil)
                }
                jobRevisions[jobId] = expectedRevision + 1
            }
            jobStatuses[jobId] = .stopped
            let json = """
            {"jobId":"\(jobId)","status":"stopped","jobRevision":\(expectedRevision + 1),"failure":null,"recorded":true,"runsUpdated":true,"reservationReleased":true,"cleanupPending":false,"coordinationPending":false,"ledgerPending":false}
            """
            return try JSONDecoder().decode(EngineHelperFactoryTransition.self, from: Data(json.utf8))
        }
        func reconcile() async throws -> EngineHelperFactoryReconcileReply { throw EngineHelperError.refused("unused") }
        func beginExport(jobId: String, expectedRevision: Int, decisionId: String) async throws -> EngineHelperFactoryExportBeginReply { throw EngineHelperError.refused("unused") }
        func getExportFiles(jobId: String, afterCursor: String?, limit: Int?) async throws -> EngineHelperFactoryExportFilesReply { throw EngineHelperError.refused("unused") }
        func finishExport(jobId: String, expectedRevision: Int, exportAttemptId: String, claimId: String, outcome: EngineHelperFactoryExportOutcome, destinationManifestDigest: String?) async throws -> EngineHelperFactoryExportFinishReply { throw EngineHelperError.refused("unused") }
    }

    private func makeClaimReply(jobId: String = "job-1",
                                phase: String = "review_1",
                                attempt: Int = 1,
                                jobRevision: Int = 2,
                                providerId: String = "codex",
                                route: String = "none",
                                callCeiling: Int = 1,
                                network: String = "none",
                                denySubprocessExec: Bool = true,
                                readOnly: [String] = [],
                                snapshotId: String? = nil,
                                authJobId: String? = nil,
                                authPhase: String? = nil,
                                deadlineAt: String = "2030-01-01T00:00:00.000Z",
                                isTestRunner: Bool = false,
                                omitSpend: Bool = false) throws -> EngineHelperFactoryPhaseClaimReply {
        let snap = snapshotId ?? FencedAgentLauncher.factorySnapshotId(jobId: jobId, phase: phase, attempt: attempt)
        let testJSON = isTestRunner
            ? """
              "runnerId": "node-test",
              "args": ["--test", "./test.mjs"],
              "env": {},
              "testFiles": ["./test.mjs"]
              """
            : ""
        let spendValue: Any = (isTestRunner || omitSpend)
            ? NSNull()
            : ["providerId": providerId, "chargeableRoute": route, "callCeiling": callCeiling]
        let obj: [String: Any] = [
            "jobId": jobId,
            "jobRevision": jobRevision,
            "recorded": true,
            "workersRegistered": false,
            "authorization": isTestRunner ? NSNull() : [
                "authorizationId": "auth-\(UUID().uuidString)",
                "jobId": authJobId ?? jobId,
                "phase": authPhase ?? phase,
                "attempt": attempt,
                "providerId": providerId,
                "chargeableRoute": route,
                "callCeiling": callCeiling,
                "consumedAt": "2026-12-19T00:00:00.000Z",
            ],
            "plan": [
                "jobId": jobId,
                "phase": phase,
                "attempt": attempt,
                "planRevision": jobRevision,
                "workOrderDigest": String(repeating: "a", count: 64),
                "deadlineAt": deadlineAt,
                "role": isTestRunner ? "runner" : "checker",
                "seat": isTestRunner ? NSNull() : ["seatName": providerId, "providerId": providerId, "modelId": "test-model"],
                "prompt": isTestRunner ? NSNull() : "check it",
                "test": isTestRunner ? try JSONSerialization.jsonObject(with: Data("{\(testJSON)}".utf8)) : NSNull(),
                "spend": spendValue,
                "fencePlan": [
                    "snapshotId": snap,
                    "worker": isTestRunner ? "registered-test-runner" : "agent",
                    "tool": isTestRunner ? "none" : providerId,
                    "writable": false,
                    "workDir": NSNull(),
                    "readOnly": readOnly,
                    "needsScratchDir": true,
                    "network": network,
                    "denySubprocessExec": denySubprocessExec,
                    "requiresProviderHostApproval": false,
                    "requiresMeteredSpendConfirmation": false,
                ],
            ],
        ]
        return try JSONDecoder().decode(EngineHelperFactoryPhaseClaimReply.self, from: JSONSerialization.data(withJSONObject: obj))
    }

    @Test("Stop Build and lock teardown while claimPhase is suspended launch zero workers (Codex F2, Claude F1)")
    func cancelDuringPendingClaimPreventsLaunch() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-f2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        let spawner = RecordingSpawner()
        let spend = FactoryPhaseSpendRegistry()
        let launcher = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend,
            runtimeDirResolver: { _, _ in [] }
        )
        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )

        // 1. Stop Build during claim.
        await helper.setClaim(try makeClaimReply(jobId: "job-stop"), hold: true)
        let stopTask = Task { try await coord.claimAndExecutePhase(jobId: "job-stop", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1) }
        await helper.waitClaimEntered()
        _ = try await coord.stopBuild(jobId: "job-stop", expectedRevision: 1)
        await helper.releaseClaim()
        do { _ = try await stopTask.value; Issue.record("Expected cancelledBeforeLaunch") }
        catch let err as FactoryCoordinatorError { #expect(err == .cancelledBeforeLaunch) }
        #expect(await spawner.specs.isEmpty)
        #expect(await coord.currentActiveJobId == nil)

        // 2. Lock / sleep teardown during claim.
        await helper.setClaim(try makeClaimReply(jobId: "job-lock"), hold: true)
        let lockTask = Task { try await coord.claimAndExecutePhase(jobId: "job-lock", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1) }
        await helper.waitClaimEntered()
        await coord.tearDownActiveBuild(reason: "lock")
        await helper.releaseClaim()
        do { _ = try await lockTask.value; Issue.record("Expected cancelledBeforeLaunch") }
        catch let err as FactoryCoordinatorError { #expect(err == .cancelledBeforeLaunch) }
        #expect(await spawner.specs.isEmpty)
        #expect(await coord.currentActiveJobId == nil)
        let lastLockRecord = await helper.recordCalls.last
        #expect(lastLockRecord?.status == .unknown)
        #expect(lastLockRecord?.failure == nil)
    }

    @Test("Refused registerWorkers cancels active worker; stdout capture and Codex checker allowedExecBinary work; deadline and claim identity are enforced (Codex F3-F7, Claude F3-F4)")
    func workerGuardsCaptureAndDeadlines() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-guards-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("readonly-project", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        let spawner = RecordingSpawner()
        let spend = FactoryPhaseSpendRegistry()
        let launcher = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend,
            runtimeDirResolver: { _, _ in [] }
        )
        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )

        // Codex F5 + F4 / Claude F3: Codex checker compiles SBPL cleanly with allowedExecBinary and captures stdout.
        await helper.setClaim(try makeClaimReply(providerId: "codex", denySubprocessExec: true, readOnly: [roDir.path]))
        let codexOut = try await coord.claimAndExecutePhase(jobId: "job-1", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
        #expect(await spawner.specs.last?.maxCapturedStdoutBytes == FactoryJobCoordinator.agentPhaseStdoutLimitBytes)
        #expect(try FactoryJobCoordinator.decodeCapturedOutput(codexOut) == "ok")

        // Registered test runner also captures bounded stdout.
        await coord.releaseActiveJob(jobId: "job-1")
        await helper.setClaim(try makeClaimReply(jobId: "job-test", phase: "test_1", denySubprocessExec: false, readOnly: [roDir.path], isTestRunner: true))
        _ = try await coord.claimAndExecutePhase(jobId: "job-test", expectedRevision: 1, phase: "test_1", attempt: 1, planRevision: 1)
        #expect(await spawner.specs.last?.maxCapturedStdoutBytes == FactoryJobCoordinator.testRunnerStdoutLimitBytes)

        // Truncated stdout fails closed.
        let truncated = FencedAgentRunOutcome(jobId: "x", fenced: true, snapshotStatus: "completed", interruptedBySleep: false, groupCleared: true, stdout: Data("partial".utf8), stdoutLimitReached: true)
        #expect(throws: FactoryCoordinatorError.outputTruncated) {
            _ = try FactoryJobCoordinator.decodeCapturedOutput(truncated)
        }

        // Codex F6: mismatched snapshotId and mismatched auth jobId are refused before launch.
        await coord.releaseActiveJob(jobId: "job-test")
        let beforeCount = await spawner.specs.count
        await helper.setClaim(try makeClaimReply(readOnly: [roDir.path], snapshotId: "fc-deadbeefdeadbeefdeadbeef"))
        do { _ = try await coord.claimAndExecutePhase(jobId: "job-1", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1); Issue.record("Expected invalidClaimReply") }
        catch let err as FactoryCoordinatorError { if case .invalidClaimReply = err {} else { Issue.record("Unexpected \(err)") } }
        await helper.setClaim(try makeClaimReply(readOnly: [roDir.path], authJobId: "other-job"))
        do { _ = try await coord.claimAndExecutePhase(jobId: "job-1", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1); Issue.record("Expected invalidClaimReply") }
        catch let err as FactoryCoordinatorError { if case .invalidClaimReply = err {} else { Issue.record("Unexpected \(err)") } }
        #expect(await spawner.specs.count == beforeCount)

        // Codex F7 / Claude F4: expired deadline fails without launching; live short deadline cancels running worker.
        await helper.setClaim(try makeClaimReply(readOnly: [roDir.path], deadlineAt: "2000-01-01T00:00:00.000Z"))
        do { _ = try await coord.claimAndExecutePhase(jobId: "job-1", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1); Issue.record("Expected deadlineExceeded") }
        catch let err as FactoryCoordinatorError { #expect(err == .deadlineExceeded) }
        #expect(await spawner.specs.count == beforeCount)

        await spawner.configure(emitPgid: nil, waitForCancel: true)
        let fracFmt = ISO8601DateFormatter()
        fracFmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let soon = fracFmt.string(from: Date().addingTimeInterval(0.35))
        await helper.setClaim(try makeClaimReply(jobId: "job-dl", readOnly: [roDir.path], deadlineAt: soon))
        do { _ = try await coord.claimAndExecutePhase(jobId: "job-dl", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1); Issue.record("Expected deadlineExceeded") }
        catch let err as FactoryCoordinatorError { #expect(err == .deadlineExceeded) }
        #expect(await spawner.didTerminateAny)

        // Codex F3: refused registerWorkers terminates the local worker and reports unknown with nil failureCode.
        await coord.releaseActiveJob(jobId: "job-dl")
        await spawner.configure(emitPgid: 4242, waitForCancel: true)
        await helper.setRefuseRegister(true)
        await helper.setClaim(try makeClaimReply(jobId: "job-reg", readOnly: [roDir.path]))
        do { _ = try await coord.claimAndExecutePhase(jobId: "job-reg", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1); Issue.record("Expected workerRegistrationRefused") }
        catch let err as FactoryCoordinatorError { #expect(err == .workerRegistrationRefused) }
        let lastRegRecord = await helper.recordCalls.last
        #expect(lastRegRecord?.status == .unknown)
        #expect(lastRegRecord?.failure == nil)
    }

    @Test("Export verifier creates missing releases/ folder safely, enforces 40 symlink hops, and rejects slash+combining-mark links (Claude F2, F5; Codex F8)")
    func verifierReleasesCreationSymlinkHopsAndUTF8Slashes() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fev-r1-\(UUID().uuidString)", isDirectory: true)
        let projectDir = base.appendingPathComponent("proj", isDirectory: true)
        let tempDir = projectDir.appendingPathComponent(".releases-export-1", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try "hi".write(to: tempDir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let inv = try FactoryExportVerifier.readReleaseTree(at: tempDir.path)

        // Claude F2: no pre-existing releases/ folder -> created safely and published.
        let dest = projectDir.appendingPathComponent("releases/job-1").path
        let pub = try FactoryExportVerifier.publishAtomicRelease(tempPath: tempDir.path, destinationPath: dest, expectedManifestDigest: inv.manifestDigest)
        #expect(pub.manifestDigest == inv.manifestDigest)

        // releases/ as symlink refused.
        let projLink = base.appendingPathComponent("proj-link", isDirectory: true)
        let tempLink = projLink.appendingPathComponent(".releases-export-2", isDirectory: true)
        try FileManager.default.createDirectory(at: tempLink, withIntermediateDirectories: true)
        try "hi".write(to: tempLink.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: projLink.appendingPathComponent("releases").path, withDestinationPath: base.path)
        #expect(throws: FactoryExportVerifierError.self) {
            _ = try FactoryExportVerifier.publishAtomicRelease(
                tempPath: tempLink.path,
                destinationPath: projLink.appendingPathComponent("releases/job-2").path,
                expectedManifestDigest: inv.manifestDigest
            )
        }

        // Codex F8: 40-link chain accepted; 41-link chain refused.
        func makeChain(length: Int) throws -> URL {
            let dir = base.appendingPathComponent("chain-\(length)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try "end".write(to: dir.appendingPathComponent("target.txt"), atomically: true, encoding: .utf8)
            var prev = "target.txt"
            for i in 1...length {
                let name = "l\(i)"
                try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent(name).path, withDestinationPath: prev)
                prev = name
            }
            return dir
        }
        _ = try FactoryExportVerifier.readReleaseTree(at: try makeChain(length: 40).path)
        #expect(throws: FactoryExportVerifierError.self) {
            _ = try FactoryExportVerifier.readReleaseTree(at: try makeChain(length: 41).path)
        }

        // Claude F5: combining mark immediately after '/' must still be caught as UTF-8 slash.
        let slashMarkDir = base.appendingPathComponent("slash-mark", isDirectory: true)
        try FileManager.default.createDirectory(at: slashMarkDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: slashMarkDir.appendingPathComponent("abs").path, withDestinationPath: "/\u{0301}etc/passwd")
        #expect(throws: FactoryExportVerifierError.self) {
            _ = try FactoryExportVerifier.readReleaseTree(at: slashMarkDir.path)
        }
        let dotDotDir = base.appendingPathComponent("dotdot-mark", isDirectory: true)
        try FileManager.default.createDirectory(at: dotDotDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: dotDotDir.appendingPathComponent("esc").path, withDestinationPath: "a/\u{0301}../../escape")
        #expect(throws: FactoryExportVerifierError.self) {
            _ = try FactoryExportVerifier.readReleaseTree(at: dotDotDir.path)
        }
    }

    // MARK: - Re-Check 2 Regression Tests (Codex F1-F7, Claude R2-F1 through R2-F5)

    @Test("Revision-enforcing Stop during pending claim settles cleanly and clears active slot (Codex F1, F4; Claude R2-F1)")
    func revisionEnforcingStopDuringPendingClaim() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-rc2-stop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        await helper.setEnforceRevisions(true)
        let spawner = RecordingSpawner()
        let spend = FactoryPhaseSpendRegistry()
        let launcher = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend,
            runtimeDirResolver: { _, _ in [] }
        )
        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )

        _ = try await coord.startAndRunSinglePhase(jobId: "job-rev", expectedRevision: 0, workOrderDigest: String(repeating: "a", count: 64))
        #expect(await coord.currentActiveJobId == "job-rev")
        await helper.setClaim(try makeClaimReply(jobId: "job-rev", jobRevision: 2), hold: true)

        let claimTask = Task {
            try await coord.claimAndExecutePhase(jobId: "job-rev", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
        }
        await helper.waitClaimEntered()

        let stopTask = Task {
            try await coord.stopBuild(jobId: "job-rev", expectedRevision: 1)
        }
        // Let stopBuild hit revision-conflict against rev 2 before releasing the claim.
        try await Task.sleep(for: .milliseconds(50))
        await helper.releaseClaim()

        let stopResult = try await stopTask.value
        #expect(stopResult.status == .stopped)
        #expect(stopResult.jobRevision == 3)

        do {
            _ = try await claimTask.value
            Issue.record("Expected cancelledBeforeLaunch")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .cancelledBeforeLaunch)
        }
        #expect(await spawner.specs.isEmpty)
        #expect(await coord.currentActiveJobId == nil)
        #expect(await helper.stopCalls.map(\.1) == [1, 2])

        // Next job starts cleanly.
        _ = try await coord.startAndRunSinglePhase(jobId: "job-next", expectedRevision: 0, workOrderDigest: String(repeating: "b", count: 64))
        #expect(await coord.currentActiveJobId == "job-next")
    }

    @Test("Lock and sleep while suspended in planProfile settle as unknown with nil failureCode and revoke spend (Codex F1, F2; Claude R2-F2)")
    func lockAndSleepDuringPlanProfileSettleAndRevoke() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-rc2-plan-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        for mode in ["lock", "sleep"] {
            let center = NotificationCenter()
            let helper = ControllableFactoryHelper()
            let fenceHelper = StubFenceHelper()
            await fenceHelper.setHoldPlan(true)
            let spawner = RecordingSpawner()
            let spend = FactoryPhaseSpendRegistry()
            let launcher = FencedAgentLauncher(
                helper: fenceHelper,
                spawner: spawner,
                hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals-\(mode).json")),
                meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: center),
                workspaceCenter: center,
                home: "/Users/invented-home",
                factorySpendRegistry: spend,
                runtimeDirResolver: { _, _ in [] }
            )
            let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
            let coord = FactoryJobCoordinator(
                helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
                runnerOverrides: [.nodeTest: "/bin/echo"],
                stagingRoot: base.appendingPathComponent("staging-\(mode)").path,
                scratchParent: base.appendingPathComponent("scratch-\(mode)"),
                workspaceCenter: center
            )
            await coord.startSleepObserver()
            let jobId = "job-\(mode)"
            let claim = try makeClaimReply(jobId: jobId, readOnly: [roDir.path])
            let auth = try #require(claim.authorization)
            await helper.setClaim(claim)

            let phaseTask = Task {
                try await coord.claimAndExecutePhase(jobId: jobId, expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
            }
            await fenceHelper.waitPlanEntered()
            if mode == "lock" {
                await coord.tearDownActiveBuild(reason: "lock")
            } else {
                center.post(name: PaidUsageEndSignals.willSleep, object: nil)
                try await Task.sleep(for: .milliseconds(50))
            }
            await fenceHelper.releasePlan()

            do {
                _ = try await phaseTask.value
                Issue.record("Expected cancelledBeforeLaunch for \(mode)")
            } catch let err as FactoryCoordinatorError {
                #expect(err == .cancelledBeforeLaunch)
            }
            #expect(await spawner.specs.isEmpty)
            #expect(await coord.currentActiveJobId == nil)
            let records = await helper.recordCalls
            #expect(records.count == 1)
            #expect(records.first?.status == .unknown)
            #expect(records.first?.failure == nil)

            do {
                try await spend.consume(
                    FactoryPhaseSpendAuthorization(
                        authorizationId: auth.authorizationId, jobId: auth.jobId, phase: auth.phase,
                        attempt: auth.attempt, providerId: auth.providerId,
                        chargeableRoute: auth.chargeableRoute.rawValue, callCeiling: auth.callCeiling
                    ),
                    providerId: auth.providerId, chargeableRoute: auth.chargeableRoute.rawValue
                )
                Issue.record("Expected un-reusable spend authorization for \(mode)")
            } catch let err as FencedAgentLaunchError {
                #expect(err == .factoryPhaseSpendNotAuthorized || err == .factoryPhaseSpendAlreadyConsumed)
            }
            #expect(!(await spend.register(FactoryPhaseSpendAuthorization(
                authorizationId: auth.authorizationId, jobId: auth.jobId, phase: auth.phase,
                attempt: auth.attempt, providerId: auth.providerId,
                chargeableRoute: auth.chargeableRoute.rawValue, callCeiling: auth.callCeiling
            ))))
            await coord.stopSleepObserver()
        }
    }

    @Test("Lock while test runner is emitting partial passing stdout throws cancelledBeforeLaunch and settles cleanly (Claude R2-F2)")
    func lockDuringRunningTestRunnerDiscardsPartialOutput() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-rc2-testcancel-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        let spawner = RecordingSpawner()
        await spawner.configure(
            emitPgid: nil,
            waitForCancel: true,
            stdoutOnCancel: Data("ℹ tests 5\nℹ pass 5\n".utf8)
        )
        let spend = FactoryPhaseSpendRegistry()
        let launcher = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend,
            runtimeDirResolver: { _, _ in [] }
        )
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher },
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )
        await helper.setClaim(try makeClaimReply(jobId: "job-test-lock", phase: "test_1", denySubprocessExec: false, readOnly: [roDir.path], isTestRunner: true))

        let task = Task {
            try await coord.claimAndExecutePhase(jobId: "job-test-lock", expectedRevision: 1, phase: "test_1", attempt: 1, planRevision: 1)
        }
        await spawner.waitForSpawnCount(1)
        await coord.tearDownActiveBuild(reason: "lock")

        do {
            _ = try await task.value
            Issue.record("Expected cancelledBeforeLaunch")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .cancelledBeforeLaunch)
        }
        #expect(await coord.currentActiveJobId == nil)
        let records = await helper.recordCalls
        #expect(records.count == 1)
        #expect(records.first?.status == .unknown)
        #expect(records.first?.failure == nil)
    }

    @Test("Throwing launcher.run settles unknown with nil failureCode, revokes spend, and clears active slot (Claude R2-F5)")
    func launcherSpawnFailureSettlesAndClearsSlot() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-rc2-spawnfail-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        let spawner = RecordingSpawner()
        await spawner.configure(throwOnSpawn: FencedAgentLaunchError.spawnFailed("boom"))
        let spend = FactoryPhaseSpendRegistry()
        let launcher = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend,
            runtimeDirResolver: { _, _ in [] }
        )
        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )
        let claim = try makeClaimReply(jobId: "job-spawn-fail", readOnly: [roDir.path])
        let auth = try #require(claim.authorization)
        await helper.setClaim(claim)

        do {
            _ = try await coord.claimAndExecutePhase(jobId: "job-spawn-fail", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
            Issue.record("Expected spawnFailed")
        } catch let err as FencedAgentLaunchError {
            if case .spawnFailed = err {} else { Issue.record("Unexpected error \(err)") }
        }
        #expect(await coord.currentActiveJobId == nil)
        let records = await helper.recordCalls
        #expect(records.count == 1)
        #expect(records.first?.status == .unknown)
        #expect(records.first?.failure == nil)

        do {
            try await spend.consume(
                FactoryPhaseSpendAuthorization(
                    authorizationId: auth.authorizationId, jobId: auth.jobId, phase: auth.phase,
                    attempt: auth.attempt, providerId: auth.providerId,
                    chargeableRoute: auth.chargeableRoute.rawValue, callCeiling: auth.callCeiling
                ),
                providerId: auth.providerId, chargeableRoute: auth.chargeableRoute.rawValue
            )
            Issue.record("Expected un-reusable spend authorization")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .factoryPhaseSpendNotAuthorized || err == .factoryPhaseSpendAlreadyConsumed)
        }
        #expect(!(await spend.register(FactoryPhaseSpendAuthorization(
            authorizationId: auth.authorizationId, jobId: auth.jobId, phase: auth.phase,
            attempt: auth.attempt, providerId: auth.providerId,
            chargeableRoute: auth.chargeableRoute.rawValue, callCeiling: auth.callCeiling
        ))))
    }

    @Test("25 consecutive immediate-exit workers with refused registerWorkers all fail closed (Codex F3; Claude R2-F3)")
    func fastExitWorkersAlwaysCatchRegistrationRefusal() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-rc2-fast-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        await helper.setRefuseRegister(true)
        let spawner = RecordingSpawner()
        await spawner.configure(emitPgid: 4242, waitForCancel: false)
        let spend = FactoryPhaseSpendRegistry()
        let launcher = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend,
            runtimeDirResolver: { _, _ in [] }
        )
        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )

        for i in 1...25 {
            let jobId = "job-fast-\(i)"
            await helper.setClaim(try makeClaimReply(jobId: jobId, readOnly: [roDir.path]))
            do {
                _ = try await coord.claimAndExecutePhase(jobId: jobId, expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
                Issue.record("Run \(i) escaped refused registerWorkers")
            } catch let err as FactoryCoordinatorError {
                #expect(err == .workerRegistrationRefused)
            }
            #expect(await coord.currentActiveJobId == nil)
        }
        let records = await helper.recordCalls
        #expect(records.count == 25)
        #expect(records.allSatisfy { $0.status == .unknown && $0.failure == nil })
    }

    @Test("Missing plan.spend and early deadline rejections refuse launch and clear active slot (Codex F5, F6; Claude R2-F1)")
    func missingSpendAndEarlyDeadlineClearSlot() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-rc2-slot-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        let spawner = RecordingSpawner()
        let spend = FactoryPhaseSpendRegistry()
        let launcher = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend,
            runtimeDirResolver: { _, _ in [] }
        )
        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )

        // Codex F5: missing plan.spend refused without launching.
        _ = try await coord.startAndRunSinglePhase(jobId: "job-nospend", expectedRevision: 0, workOrderDigest: String(repeating: "a", count: 64))
        await helper.setClaim(try makeClaimReply(jobId: "job-nospend", readOnly: [roDir.path], omitSpend: true))
        do {
            _ = try await coord.claimAndExecutePhase(jobId: "job-nospend", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
            Issue.record("Expected invalidClaimReply for missing spend descriptor")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .invalidClaimReply("missing spend descriptor"))
        }
        #expect(await spawner.specs.isEmpty)
        #expect(await coord.currentActiveJobId == nil)

        // Codex F6: early expired deadline clears active slot.
        _ = try await coord.startAndRunSinglePhase(jobId: "job-exp-dl", expectedRevision: 0, workOrderDigest: String(repeating: "b", count: 64))
        await helper.setClaim(try makeClaimReply(jobId: "job-exp-dl", readOnly: [roDir.path], deadlineAt: "2000-01-01T00:00:00.000Z"))
        do {
            _ = try await coord.claimAndExecutePhase(jobId: "job-exp-dl", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
            Issue.record("Expected deadlineExceeded")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .deadlineExceeded)
        }
        #expect(await spawner.specs.isEmpty)
        #expect(await coord.currentActiveJobId == nil)

        // Codex F6: early unparseable deadline clears active slot.
        _ = try await coord.startAndRunSinglePhase(jobId: "job-bad-dl", expectedRevision: 0, workOrderDigest: String(repeating: "c", count: 64))
        await helper.setClaim(try makeClaimReply(jobId: "job-bad-dl", readOnly: [roDir.path], deadlineAt: "not-a-date"))
        do {
            _ = try await coord.claimAndExecutePhase(jobId: "job-bad-dl", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
            Issue.record("Expected invalidClaimReply for invalid deadlineAt")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .invalidClaimReply("invalid deadlineAt"))
        }
        #expect(await spawner.specs.isEmpty)
        #expect(await coord.currentActiveJobId == nil)

        // Next job starts cleanly.
        _ = try await coord.startAndRunSinglePhase(jobId: "job-after", expectedRevision: 0, workOrderDigest: String(repeating: "d", count: 64))
        #expect(await coord.currentActiveJobId == "job-after")
    }

    @Test("Symlinked projectRoot is refused even when releases/ already exists (Codex F7; Claude R2-F4)")
    func symlinkedProjectRootRefusedWithExistingReleases() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fev-rc2-sym-\(UUID().uuidString)", isDirectory: true)
        let realProj = base.appendingPathComponent("real-proj", isDirectory: true)
        let tempDir = realProj.appendingPathComponent(".releases-export-1", isDirectory: true)
        let releasesDir = realProj.appendingPathComponent("releases", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: releasesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        try "hi".write(to: tempDir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let inv = try FactoryExportVerifier.readReleaseTree(at: tempDir.path)

        let symProj = base.appendingPathComponent("sym-proj")
        try FileManager.default.createSymbolicLink(atPath: symProj.path, withDestinationPath: realProj.path)
        let dest = symProj.appendingPathComponent("releases/job-sym").path

        do {
            _ = try FactoryExportVerifier.publishAtomicRelease(
                tempPath: tempDir.path,
                destinationPath: dest,
                expectedManifestDigest: inv.manifestDigest
            )
            Issue.record("Expected unsafeFile for symlinked projectRoot")
        } catch let err as FactoryExportVerifierError {
            if case .unsafeFile = err {} else { Issue.record("Unexpected error \(err)") }
        }
        #expect(!FileManager.default.fileExists(atPath: realProj.appendingPathComponent("releases/job-sym").path))
    }

    // MARK: - Re-Check 3 Regression Tests (Codex R3-F1..R3-F3, Claude R3-F1..R3-F5)

    private actor GateBox {
        private var hold = false
        private var entered = false
        private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
        private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

        func arm() {
            hold = true
            entered = false
        }

        func hitIfArmed() async {
            guard hold else { return }
            hold = false
            entered = true
            let ew = enteredWaiters
            enteredWaiters.removeAll()
            ew.forEach { $0.resume() }
            await withCheckedContinuation { releaseWaiters.append($0) }
        }

        func waitEntered() async {
            if entered { return }
            await withCheckedContinuation { enteredWaiters.append($0) }
        }

        func release() {
            let rw = releaseWaiters
            releaseWaiters.removeAll()
            rw.forEach { $0.resume() }
        }
    }

    @Test("Duplicate claim on same job refuses without detaching active worker from Stop (Codex R3-F1; Claude R3-F1)")
    func duplicateClaimDoesNotDetachRunningWorker() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-r3-dup-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        let spawner = RecordingSpawner()
        await spawner.configure(emitPgid: nil, waitForCancel: true)
        let spend = FactoryPhaseSpendRegistry()
        let launcher = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend,
            runtimeDirResolver: { _, _ in [] }
        )
        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )
        _ = try await coord.startAndRunSinglePhase(jobId: "job-dup", expectedRevision: 0, workOrderDigest: String(repeating: "a", count: 64))
        await helper.setClaim(try makeClaimReply(jobId: "job-dup", readOnly: [roDir.path]))

        let first = Task {
            try await coord.claimAndExecutePhase(jobId: "job-dup", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
        }
        await spawner.waitForSpawnCount(1)

        do {
            _ = try await coord.claimAndExecutePhase(jobId: "job-dup", expectedRevision: 2, phase: "review_1", attempt: 1, planRevision: 2)
            Issue.record("Expected jobAlreadyActive on duplicate claim")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .jobAlreadyActive("job-dup"))
        }
        #expect(await coord.currentActiveJobId == "job-dup")

        let stopped = try await coord.stopBuild(jobId: "job-dup", expectedRevision: 2)
        #expect(stopped.status == .stopped)
        #expect(await spawner.didTerminateAny)
        do {
            _ = try await first.value
            Issue.record("Expected cancelledBeforeLaunch")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .cancelledBeforeLaunch)
        }
        #expect(await coord.currentActiveJobId == nil)
    }

    @Test("Delayed tearDownActiveBuild never clears a newer build's active state (Codex R3-F2)")
    func delayedTeardownPreservesNewerBuildOwnership() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-r3-td-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        let spawner = RecordingSpawner()
        await spawner.configure(emitPgid: nil, waitForCancel: true)
        let spend = FactoryPhaseSpendRegistry()
        let launcher = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend,
            runtimeDirResolver: { _, _ in [] }
        )
        let providerGate = GateBox()
        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend,
            fencedLauncherProvider: {
                await providerGate.hitIfArmed()
                return launcher
            },
            cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )

        _ = try await coord.startAndRunSinglePhase(jobId: "job-a", expectedRevision: 0, workOrderDigest: String(repeating: "a", count: 64))
        await helper.setClaim(try makeClaimReply(jobId: "job-a", readOnly: [roDir.path]))
        let taskA = Task {
            try await coord.claimAndExecutePhase(jobId: "job-a", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
        }
        await spawner.waitForSpawnCount(1)

        await providerGate.arm()
        let delayedTeardown = Task { await coord.tearDownActiveBuild(reason: "lock") }
        await providerGate.waitEntered()

        _ = try await coord.stopBuild(jobId: "job-a", expectedRevision: 2)
        do { _ = try await taskA.value } catch {}

        _ = try await coord.startAndRunSinglePhase(jobId: "job-b", expectedRevision: 0, workOrderDigest: String(repeating: "b", count: 64))
        await helper.setClaim(try makeClaimReply(jobId: "job-b", readOnly: [roDir.path]))
        let taskB = Task {
            try await coord.claimAndExecutePhase(jobId: "job-b", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
        }
        await spawner.waitForSpawnCount(2)
        #expect(await coord.currentActiveJobId == "job-b")

        await providerGate.release()
        await delayedTeardown.value
        #expect(await coord.currentActiveJobId == "job-b")

        let stoppedB = try await coord.stopBuild(jobId: "job-b", expectedRevision: 2)
        #expect(stoppedB.status == .stopped)
        let handles = await spawner.handles
        #expect(handles.count == 2)
        #expect(handles[1].terminateCalled)
        do { _ = try await taskB.value } catch {}
    }

    @Test("Stop suspended in launcher lookup returns already-saved settlement instead of revision-conflict (Codex R3-F3)")
    func stopReturnsAlreadySavedSettlementAfterSuspension() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-r3-settled-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        await helper.setEnforceRevisions(true)
        let spawner = RecordingSpawner()
        await spawner.configure(emitPgid: nil, waitForCancel: true)
        let spend = FactoryPhaseSpendRegistry()
        let launcher = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend,
            runtimeDirResolver: { _, _ in [] }
        )
        let stopGate = GateBox()
        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend,
            fencedLauncherProvider: {
                await stopGate.hitIfArmed()
                return launcher
            },
            cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )

        _ = try await coord.startAndRunSinglePhase(jobId: "job-s", expectedRevision: 0, workOrderDigest: String(repeating: "a", count: 64))
        await helper.setClaim(try makeClaimReply(jobId: "job-s", jobRevision: 2, readOnly: [roDir.path]))
        let phaseTask = Task {
            try await coord.claimAndExecutePhase(jobId: "job-s", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
        }
        await spawner.waitForSpawnCount(1)

        await stopGate.arm()
        let stopTask = Task { try await coord.stopBuild(jobId: "job-s", expectedRevision: 1) }
        await stopGate.waitEntered()

        // Exit the running worker so the phase settles Stop at revision 2 -> 3 while stopBuild is suspended.
        let handles = await spawner.handles
        _ = await handles[0].terminateGroup()
        do {
            _ = try await phaseTask.value
            Issue.record("Expected cancelledBeforeLaunch")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .cancelledBeforeLaunch)
        }

        await stopGate.release()
        let result = try await stopTask.value
        #expect(result.status == .stopped)
        #expect(result.jobRevision == 3)
        #expect(await coord.currentActiveJobId == nil)
    }

    @Test("50 racing trials of recordPhase/nextStep/claimAndExecutePhase against Stop never hang or launch after Stop (Claude R3-F2)")
    func driverTransitionAndStopRaceNeverHangsOrLaunches() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-r3-race-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        for i in 1...50 {
            let jobId = "job-race-\(i)"
            let helper = ControllableFactoryHelper()
            await helper.setEnforceRevisions(true)
            await helper.setRecordReplyStatus(.running)
            let spawner = RecordingSpawner()
            await spawner.configure(emitPgid: nil, waitForCancel: false)
            let spend = FactoryPhaseSpendRegistry()
            let launcher = FencedAgentLauncher(
                helper: StubFenceHelper(),
                spawner: spawner,
                hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals-\(i).json")),
                meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
                workspaceCenter: NotificationCenter(),
                home: "/Users/invented-home",
                factorySpendRegistry: spend,
                runtimeDirResolver: { _, _ in [] }
            )
            let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
            let coord = FactoryJobCoordinator(
                helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
                runnerOverrides: [.nodeTest: "/bin/echo"],
                stagingRoot: base.appendingPathComponent("staging-\(i)").path,
                scratchParent: base.appendingPathComponent("scratch-\(i)"),
                workspaceCenter: NotificationCenter()
            )
            _ = try await coord.startAndRunSinglePhase(jobId: jobId, expectedRevision: 0, workOrderDigest: String(repeating: "a", count: 64))
            await helper.setClaim(try makeClaimReply(jobId: jobId, jobRevision: 3, readOnly: [roDir.path]))

            let driverTask = Task {
                let recorded = try await coord.recordPhase(jobId: jobId, expectedRevision: 1, phase: "build", attempt: 1, status: .pass)
                if i % 2 == 0 {
                    _ = try await coord.nextStep(jobId: jobId, expectedRevision: recorded.jobRevision)
                }
                _ = try await coord.claimAndExecutePhase(jobId: jobId, expectedRevision: recorded.jobRevision, phase: "review_1", attempt: 1, planRevision: recorded.jobRevision)
            }
            let stopTask = Task {
                try await coord.stopBuild(jobId: jobId, expectedRevision: 1)
            }
            let stopped = try await stopTask.value
            #expect(stopped.status == .stopped)
            do { _ = try await driverTask.value } catch {}
            #expect(await coord.currentActiveJobId == nil)
        }
    }

    @Test("Two simultaneous Stop calls on a pending claim and on a running job both return stopped (Claude R3-F3)")
    func simultaneousStopCallsBothReturnStopped() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-r3-2stop-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        await helper.setEnforceRevisions(true)
        let spawner = RecordingSpawner()
        await spawner.configure(emitPgid: nil, waitForCancel: true)
        let spend = FactoryPhaseSpendRegistry()
        let launcher = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend,
            runtimeDirResolver: { _, _ in [] }
        )
        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )

        // 1. Pending claim.
        _ = try await coord.startAndRunSinglePhase(jobId: "job-2s-1", expectedRevision: 0, workOrderDigest: String(repeating: "a", count: 64))
        await helper.setClaim(try makeClaimReply(jobId: "job-2s-1", jobRevision: 2, readOnly: [roDir.path]), hold: true)
        let claimTask = Task {
            try await coord.claimAndExecutePhase(jobId: "job-2s-1", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
        }
        await helper.waitClaimEntered()
        let s1 = Task { try await coord.stopBuild(jobId: "job-2s-1", expectedRevision: 1) }
        let s2 = Task { try await coord.stopBuild(jobId: "job-2s-1", expectedRevision: 1) }
        try await Task.sleep(for: .milliseconds(30))
        await helper.releaseClaim()
        #expect(try await s1.value.status == .stopped)
        #expect(try await s2.value.status == .stopped)
        do { _ = try await claimTask.value } catch {}
        #expect(await coord.currentActiveJobId == nil)

        // 2. Running worker.
        _ = try await coord.startAndRunSinglePhase(jobId: "job-2s-2", expectedRevision: 0, workOrderDigest: String(repeating: "b", count: 64))
        await helper.setClaim(try makeClaimReply(jobId: "job-2s-2", jobRevision: 2, readOnly: [roDir.path]), hold: false)
        let runTask = Task {
            try await coord.claimAndExecutePhase(jobId: "job-2s-2", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
        }
        await spawner.waitForSpawnCount(1)
        let r1 = Task { try await coord.stopBuild(jobId: "job-2s-2", expectedRevision: 1) }
        let r2 = Task { try await coord.stopBuild(jobId: "job-2s-2", expectedRevision: 1) }
        #expect(try await r1.value.status == .stopped)
        #expect(try await r2.value.status == .stopped)
        do { _ = try await runTask.value } catch {}
        #expect(await coord.currentActiveJobId == nil)
    }

    @Test("publishAtomicRelease rejects non-normalized destination paths including /./, /../, //, and trailing slash (Claude R3-F4)")
    func publishAtomicReleaseRejectsNonNormalizedDestinationPaths() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fev-r3-norm-\(UUID().uuidString)", isDirectory: true)
        let realProj = base.appendingPathComponent("real-proj", isDirectory: true)
        let tempDir = realProj.appendingPathComponent(".releases-export-1", isDirectory: true)
        let releasesDir = realProj.appendingPathComponent("releases", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: releasesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try "hi".write(to: tempDir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let inv = try FactoryExportVerifier.readReleaseTree(at: tempDir.path)

        let symProj = base.appendingPathComponent("sym-proj")
        try FileManager.default.createSymbolicLink(atPath: symProj.path, withDestinationPath: realProj.path)

        let badDestinations = [
            "\(symProj.path)/./releases/job-dot",
            "\(realProj.path)/../real-proj/releases/job-dotdot",
            "\(realProj.path)//releases/job-dbl",
            "\(realProj.path)/releases/job-trail/",
        ]
        for bad in badDestinations {
            do {
                _ = try FactoryExportVerifier.publishAtomicRelease(
                    tempPath: tempDir.path,
                    destinationPath: bad,
                    expectedManifestDigest: inv.manifestDigest
                )
                Issue.record("Expected unsafeFile for non-normalized destination \(bad)")
            } catch let err as FactoryExportVerifierError {
                if case .unsafeFile = err {} else { Issue.record("Unexpected error \(err) for \(bad)") }
            }
        }
        let entries = try FileManager.default.contentsOfDirectory(atPath: releasesDir.path)
        #expect(entries.isEmpty)
    }

    @Test("Post-claim refusals settle unknown with nil failureCode and clear active slot (Claude R3-F5)")
    func postClaimRefusalsSettleInterrupted() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-r3-settle-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        let spawner = RecordingSpawner()
        let spend = FactoryPhaseSpendRegistry()
        let launcher = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend,
            runtimeDirResolver: { _, _ in [] }
        )
        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
            runnerOverrides: [.nodeTest: ""],
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )

        // 1. Missing plan.spend
        await helper.setClaim(try makeClaimReply(jobId: "job-r3-spend", readOnly: [roDir.path], omitSpend: true))
        do { _ = try await coord.claimAndExecutePhase(jobId: "job-r3-spend", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1); Issue.record("Expected missing spend error") } catch {}
        #expect(await coord.currentActiveJobId == nil)

        // 2. Invalid deadlineAt
        await helper.setClaim(try makeClaimReply(jobId: "job-r3-dl", readOnly: [roDir.path], deadlineAt: "not-a-date"))
        do { _ = try await coord.claimAndExecutePhase(jobId: "job-r3-dl", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1); Issue.record("Expected invalid deadline error") } catch {}
        #expect(await coord.currentActiveJobId == nil)

        // 3. Unsupported lane
        await helper.setClaim(try makeClaimReply(jobId: "job-r3-lane", providerId: "unknown-lane", readOnly: [roDir.path]))
        do { _ = try await coord.claimAndExecutePhase(jobId: "job-r3-lane", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1); Issue.record("Expected unsupported lane error") } catch {}
        #expect(await coord.currentActiveJobId == nil)

        // 4. Unavailable registered test runner (Claude R4-P3 #3)
        await helper.setClaim(try makeClaimReply(jobId: "job-r3-runner", phase: "test_1", denySubprocessExec: false, readOnly: [roDir.path], isTestRunner: true))
        do {
            _ = try await coord.claimAndExecutePhase(jobId: "job-r3-runner", expectedRevision: 1, phase: "test_1", attempt: 1, planRevision: 1)
            Issue.record("Expected unsupportedTestRunner error")
        } catch let err as FencedAgentLaunchError {
            if case .unsupportedTestRunner = err {} else { Issue.record("Unexpected error \(err)") }
        }
        #expect(await coord.currentActiveJobId == nil)

        let records = await helper.recordCalls
        #expect(records.count == 4)
        #expect(records.allSatisfy { $0.status == .unknown && $0.failure == nil })
        #expect(await spawner.specs.isEmpty)
    }

    // MARK: - Re-Check 4 Regression Tests (Codex R4-F1..R4-F3, Claude R4-P3 #1-#3)

    @Test("Lock teardown during suspended recordPhase or between steps blocks subsequent claim (Codex R4-F1; Claude R4-P3 #1)")
    func lockTeardownBlocksDelayedAndBetweenStepClaims() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-r4-lock-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        // 1. Lock while recordPhase reply is suspended.
        let helper1 = ControllableFactoryHelper()
        await helper1.setEnforceRevisions(true)
        await helper1.setRecordReplyStatus(.running)
        let spawner1 = RecordingSpawner()
        await spawner1.configure(emitPgid: nil, waitForCancel: false)
        let spend1 = FactoryPhaseSpendRegistry()
        let launcher1 = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner1,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals-1.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend1,
            runtimeDirResolver: { _, _ in [] }
        )
        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
        let coord1 = FactoryJobCoordinator(
            helper: helper1, spendRegistry: spend1, fencedLauncherProvider: { launcher1 }, cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging-1").path,
            scratchParent: base.appendingPathComponent("scratch-1"),
            workspaceCenter: NotificationCenter()
        )
        _ = try await coord1.startAndRunSinglePhase(jobId: "job-r4-l1", expectedRevision: 0, workOrderDigest: String(repeating: "a", count: 64))
        await helper1.setClaim(try makeClaimReply(jobId: "job-r4-l1", jobRevision: 2, readOnly: [roDir.path]))
        _ = try await coord1.claimAndExecutePhase(jobId: "job-r4-l1", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
        #expect(await spawner1.specs.count == 1)

        await helper1.setHoldRecord(true)
        let recordTask = Task {
            try await coord1.recordPhase(jobId: "job-r4-l1", expectedRevision: 2, phase: "review_1", attempt: 1, status: .pass)
        }
        await helper1.waitRecordEntered()
        await coord1.tearDownActiveBuild(reason: "lock")
        #expect(await coord1.currentActiveJobId == nil)

        await helper1.releaseRecord()
        let recorded = try await recordTask.value
        _ = try await coord1.nextStep(jobId: "job-r4-l1", expectedRevision: recorded.jobRevision)
        await helper1.setClaim(try makeClaimReply(jobId: "job-r4-l1", attempt: 2, jobRevision: 4, readOnly: [roDir.path]))
        do {
            _ = try await coord1.claimAndExecutePhase(jobId: "job-r4-l1", expectedRevision: recorded.jobRevision, phase: "review_1", attempt: 2, planRevision: recorded.jobRevision)
            Issue.record("Expected cancelledBeforeLaunch after lock during recordPhase")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .cancelledBeforeLaunch)
        }
        #expect(await spawner1.specs.count == 1)
        #expect(await coord1.currentActiveJobId == nil)

        // 2. Lock cleanly between completed recordPhase and next claimAndExecutePhase.
        let helper2 = ControllableFactoryHelper()
        await helper2.setEnforceRevisions(true)
        await helper2.setRecordReplyStatus(.running)
        let spawner2 = RecordingSpawner()
        let spend2 = FactoryPhaseSpendRegistry()
        let launcher2 = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner2,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals-2.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend2,
            runtimeDirResolver: { _, _ in [] }
        )
        let coord2 = FactoryJobCoordinator(
            helper: helper2, spendRegistry: spend2, fencedLauncherProvider: { launcher2 }, cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging-2").path,
            scratchParent: base.appendingPathComponent("scratch-2"),
            workspaceCenter: NotificationCenter()
        )
        _ = try await coord2.startAndRunSinglePhase(jobId: "job-r4-l2", expectedRevision: 0, workOrderDigest: String(repeating: "b", count: 64))
        _ = try await coord2.recordPhase(jobId: "job-r4-l2", expectedRevision: 1, phase: "build", attempt: 1, status: .pass)
        await coord2.tearDownActiveBuild(reason: "lock")
        await helper2.setClaim(try makeClaimReply(jobId: "job-r4-l2", jobRevision: 3, readOnly: [roDir.path]))
        do {
            _ = try await coord2.claimAndExecutePhase(jobId: "job-r4-l2", expectedRevision: 2, phase: "review_1", attempt: 1, planRevision: 2)
            Issue.record("Expected cancelledBeforeLaunch after lock between steps")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .cancelledBeforeLaunch)
        }
        #expect(await spawner2.specs.isEmpty)
        #expect(await coord2.currentActiveJobId == nil)
    }

    @Test("Stop during committed-but-delayed Start waits and settles stopped at the committed revision (Codex R4-F2)")
    func stopDuringCommittedDelayedStartSettlesStopped() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-r4-startstop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        await helper.setEnforceRevisions(true)
        await helper.setHoldStart(true)
        let spend = FactoryPhaseSpendRegistry()
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend, fencedLauncherProvider: { nil },
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )

        let startTask = Task {
            try await coord.startAndRunSinglePhase(jobId: "job-r4-start", expectedRevision: 5, workOrderDigest: String(repeating: "a", count: 64))
        }
        await helper.waitStartEntered()

        let stopTask = Task {
            try await coord.stopBuild(jobId: "job-r4-start", expectedRevision: 5)
        }
        // Let stopBuild hit revision-conflict against committed revision 6 before releasing Start's reply.
        try await Task.sleep(for: .milliseconds(50))
        await helper.releaseStart()

        let stopped = try await stopTask.value
        #expect(stopped.status == .stopped)
        #expect(stopped.jobRevision == 7)
        do {
            _ = try await startTask.value
            Issue.record("Expected cancelledBeforeLaunch from startAndRunSinglePhase")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .cancelledBeforeLaunch)
        }
        #expect(await helper.status(for: "job-r4-start") == .stopped)
        #expect(await helper.currentRevision(for: "job-r4-start") == 7)
        #expect(await coord.currentActiveJobId == nil)
    }

    @Test("Stop after completed lock cleanup preserves terminal unknown status as jobAlreadyEnded (Codex R4-F3)")
    func stopAfterLockCleanupReturnsJobAlreadyEndedUnknown() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-r4-ended-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        await helper.setEnforceRevisions(true)
        let spawner = RecordingSpawner()
        await spawner.configure(emitPgid: nil, waitForCancel: true)
        let spend = FactoryPhaseSpendRegistry()
        let launcher = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend,
            runtimeDirResolver: { _, _ in [] }
        )
        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )

        _ = try await coord.startAndRunSinglePhase(jobId: "job-r4-unk", expectedRevision: 0, workOrderDigest: String(repeating: "a", count: 64))
        await helper.setClaim(try makeClaimReply(jobId: "job-r4-unk", jobRevision: 2, readOnly: [roDir.path]))
        let phaseTask = Task {
            try await coord.claimAndExecutePhase(jobId: "job-r4-unk", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
        }
        await spawner.waitForSpawnCount(1)
        await coord.tearDownActiveBuild(reason: "lock")
        do {
            _ = try await phaseTask.value
            Issue.record("Expected cancelledBeforeLaunch")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .cancelledBeforeLaunch)
        }
        #expect(await helper.status(for: "job-r4-unk") == .unknown)
        #expect(await helper.currentRevision(for: "job-r4-unk") == 3)

        do {
            _ = try await coord.stopBuild(jobId: "job-r4-unk", expectedRevision: 1)
            Issue.record("Expected jobAlreadyEnded(status: .unknown, jobRevision: 3)")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .jobAlreadyEnded(status: .unknown, jobRevision: 3))
        }
        #expect(await coord.currentActiveJobId == nil)
    }

    // MARK: - Re-Check 5 Regression Tests (Codex R5-F1, R5-F3; Claude F2, F3)

    @Test("Stale claim refusal and launcherUnavailable preserve lock teardown blocking (Codex R5-F1; Claude F2)")
    func staleClaimAndUnavailableLauncherCannotDefeatLockTeardown() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-r5-stale-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        await helper.setEnforceRevisions(true)
        await helper.setRecordReplyStatus(.running)
        let spawner = RecordingSpawner()
        await spawner.configure(emitPgid: nil, waitForCancel: false)
        let spend = FactoryPhaseSpendRegistry()
        let launcher = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend,
            runtimeDirResolver: { _, _ in [] }
        )
        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )

        // 1. Start, claim, complete build -> running revision 3.
        _ = try await coord.startAndRunSinglePhase(jobId: "job-r5-stale", expectedRevision: 0, workOrderDigest: String(repeating: "a", count: 64))
        await helper.setClaim(try makeClaimReply(jobId: "job-r5-stale", phase: "build", jobRevision: 2, readOnly: [roDir.path]))
        _ = try await coord.claimAndExecutePhase(jobId: "job-r5-stale", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
        _ = try await coord.recordPhase(jobId: "job-r5-stale", expectedRevision: 2, phase: "build", attempt: 1, status: .pass)
        #expect(await spawner.specs.count == 1)
        #expect(await helper.currentRevision(for: "job-r5-stale") == 3)

        // 2. Stale build claim at rev 1 throws revision-conflict while preserving running ownership.
        do {
            _ = try await coord.claimAndExecutePhase(jobId: "job-r5-stale", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
            Issue.record("Expected revision-conflict on stale claim")
        } catch let err as EngineHelperV5Error {
            if case .refused(let reason, _, _) = err { #expect(reason == "revision-conflict") }
            else { Issue.record("Unexpected v5 error \(err)") }
        }
        #expect(await coord.currentActiveJobId == "job-r5-stale")

        // 3. Refresh via nextStep, lock, then attempt current review_1 claim -> blocked.
        _ = try await coord.nextStep(jobId: "job-r5-stale", expectedRevision: 3)
        await coord.tearDownActiveBuild(reason: "lock")
        #expect(await coord.currentActiveJobId == nil)
        await helper.setClaim(try makeClaimReply(jobId: "job-r5-stale", phase: "review_1", jobRevision: 4, readOnly: [roDir.path]))
        do {
            _ = try await coord.claimAndExecutePhase(jobId: "job-r5-stale", expectedRevision: 3, phase: "review_1", attempt: 1, planRevision: 3)
            Issue.record("Expected cancelledBeforeLaunch after lock following stale claim")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .cancelledBeforeLaunch)
        }
        #expect(await spawner.specs.count == 1)
        #expect(await coord.currentActiveJobId == nil)

        // 4. launcherUnavailable followed by lock also blocks subsequent claim.
        let unavailableHelper = ControllableFactoryHelper()
        await unavailableHelper.setEnforceRevisions(true)
        let unavailableCoord = FactoryJobCoordinator(
            helper: unavailableHelper, spendRegistry: spend, fencedLauncherProvider: { nil }, cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging-u").path,
            scratchParent: base.appendingPathComponent("scratch-u"),
            workspaceCenter: NotificationCenter()
        )
        _ = try await unavailableCoord.startAndRunSinglePhase(jobId: "job-r5-unavail", expectedRevision: 0, workOrderDigest: String(repeating: "b", count: 64))
        do {
            _ = try await unavailableCoord.claimAndExecutePhase(jobId: "job-r5-unavail", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
            Issue.record("Expected launcherUnavailable")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .launcherUnavailable)
        }
        await unavailableCoord.tearDownActiveBuild(reason: "lock")
        do {
            _ = try await unavailableCoord.claimAndExecutePhase(jobId: "job-r5-unavail", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
            Issue.record("Expected cancelledBeforeLaunch after launcherUnavailable + lock")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .cancelledBeforeLaunch)
        }
        #expect(await unavailableCoord.currentActiveJobId == nil)
    }

    @Test("claimAndExecutePhase rejects overlap with an in-flight startAndRunSinglePhase (Claude F3)")
    func claimRejectsOverlapWithDelayedStart() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-r5-overlap-\(UUID().uuidString)", isDirectory: true)
        let roDir = base.appendingPathComponent("ro", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let helper = ControllableFactoryHelper()
        await helper.setEnforceRevisions(true)
        await helper.setHoldStart(true)
        let spawner = RecordingSpawner()
        await spawner.configure(emitPgid: nil, waitForCancel: true)
        let spend = FactoryPhaseSpendRegistry()
        let launcher = FencedAgentLauncher(
            helper: StubFenceHelper(),
            spawner: spawner,
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: spend,
            runtimeDirResolver: { _, _ in [] }
        )
        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")
        let coord = FactoryJobCoordinator(
            helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
            runnerOverrides: [.nodeTest: "/bin/echo"],
            stagingRoot: base.appendingPathComponent("staging").path,
            scratchParent: base.appendingPathComponent("scratch"),
            workspaceCenter: NotificationCenter()
        )

        let startTask = Task {
            try await coord.startAndRunSinglePhase(jobId: "job-r5-ov", expectedRevision: 0, workOrderDigest: String(repeating: "a", count: 64))
        }
        await helper.waitStartEntered()

        do {
            _ = try await coord.claimAndExecutePhase(jobId: "job-r5-ov", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
            Issue.record("Expected jobAlreadyActive during in-flight Start")
        } catch let err as FactoryCoordinatorError {
            #expect(err == .jobAlreadyActive("job-r5-ov"))
        }

        await helper.releaseStart()
        _ = try await startTask.value

        await helper.setClaim(try makeClaimReply(jobId: "job-r5-ov", jobRevision: 2, readOnly: [roDir.path]))
        let phaseTask = Task {
            try await coord.claimAndExecutePhase(jobId: "job-r5-ov", expectedRevision: 1, phase: "review_1", attempt: 1, planRevision: 1)
        }
        await spawner.waitForSpawnCount(1)
        let stopped = try await coord.stopBuild(jobId: "job-r5-ov", expectedRevision: 2)
        #expect(stopped.status == .stopped)
        #expect(await spawner.didTerminateAny)
        do { _ = try await phaseTask.value } catch {}
        #expect(await coord.currentActiveJobId == nil)
    }

    @Test("Delayed recordPhase reply never overwrites a completed Stop in ControllableFactoryHelper (Codex R5-F3)")
    func mockHelperCommitsRecordBeforeDelay() async throws {
        let helper = ControllableFactoryHelper()
        await helper.setEnforceRevisions(true)
        await helper.setRecordReplyStatus(.running)
        _ = try await helper.startJob(jobId: "job-r5-mock", expectedRevision: 0, workOrderDigest: String(repeating: "a", count: 64), stagingRoot: "/tmp/s")
        await helper.setHoldRecord(true)

        let recTask = Task {
            try await helper.recordPhase(jobId: "job-r5-mock", expectedRevision: 1, phase: "build", attempt: 1, status: .pass, failureCode: nil, findings: nil, disputes: nil, testsRun: nil, testsPassed: nil, summary: nil)
        }
        await helper.waitRecordEntered()
        // Record already committed revision 2 (.running); Stop at revision 2 succeeds -> revision 3 (.stopped).
        let stopRes = try await helper.stopJob(jobId: "job-r5-mock", expectedRevision: 2)
        #expect(stopRes.status == .stopped)
        #expect(stopRes.jobRevision == 3)
        await helper.releaseRecord()
        _ = try await recTask.value
        #expect(await helper.status(for: "job-r5-mock") == .stopped)
        #expect(await helper.currentRevision(for: "job-r5-mock") == 3)
    }

    @Test("parseCounts combines XCTest and Swift Testing totals accurately under Swift 6 (Codex PR #388 P1 4991857942)")
    func parseCountsCombinesXCTestAndSwiftTesting() {
        // 1. XCTest-only Swift 6 Linux output followed by Swift Testing 0-test summary.
        let linuxXCTestOnly = """
        Test Suite 'All tests' passed at 2026-12-20 07:15:00.000
        \t Executed 1 test, with 0 failures (0 unexpected) in 0.001 (0.001) seconds
        \u{001B}[32m✔\u{001B}[0m Test run with 0 tests passed after 0.001 seconds.
        """
        let linuxRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: linuxXCTestOnly)
        #expect(linuxRes?.run == 1)
        #expect(linuxRes?.passed == 1)

        // 2. XCTest-only with failure + trailing Swift Testing 0-test pass.
        let xcWithFailure = """
        Test Suite 'SampleTests' failed at 2026-12-20 07:15:00.000
        \t Executed 3 tests, with 1 failure (0 unexpected) in 0.020 (0.020) seconds
        Test Suite 'All tests' failed at 2026-12-20 07:15:00.001
        \t Executed 3 tests, with 1 failure (0 unexpected) in 0.021 (0.021) seconds
        ✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.
        """
        let xcFailRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: xcWithFailure)
        #expect(xcFailRes?.run == 3)
        #expect(xcFailRes?.passed == 2)

        // 3. XCTest with skipped tests + Swift Testing 0-test pass.
        let xcWithSkipped = """
        Test Suite 'Selected tests' passed at 2026-12-20 07:15:00.000
        \t Executed 10 tests, with 4 tests skipped and 0 failures (0 unexpected) in 0.425 (0.426) seconds
        ✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.
        """
        let xcSkipRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: xcWithSkipped)
        #expect(xcSkipRes?.run == 6)
        #expect(xcSkipRes?.passed == 6)

        // 4. XCTest all skipped + Swift Testing 0 tests.
        let xcAllSkipped = """
        Test Suite 'All tests' passed at 2026-12-20 07:15:00.000
        \t Executed 4 tests, with 4 tests skipped and 0 failures (0 unexpected) in 0.005 (0.005) seconds
        ✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.
        """
        let xcAllSkipRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: xcAllSkipped)
        #expect(xcAllSkipRes?.run == 0)
        #expect(xcAllSkipRes?.passed == 0)

        // 5. Swift-Testing-only with leading XCTest 0 tests.
        let stOnly = """
        Test Suite 'All tests' passed at 2026-12-20 07:15:00.000
        \t Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.000) seconds
        ✔ Test run with 12 tests in 2 suites passed after 0.015 seconds.
        """
        let stOnlyRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: stOnly)
        #expect(stOnlyRes?.run == 12)
        #expect(stOnlyRes?.passed == 12)

        // 6. Hybrid multi-target XCTest + Swift Testing without double-counting nested suites.
        let hybrid = """
        Test Suite 'InnerSuite' passed at 2026-12-20 07:15:00.000
        \t Executed 5 tests, with 0 failures (0 unexpected) in 0.010 (0.010) seconds
        Test Suite 'All tests' passed at 2026-12-20 07:15:00.001
        \t Executed 5 tests, with 0 failures (0 unexpected) in 0.011 (0.011) seconds
        Test Suite 'Selected tests' passed at 2026-12-20 07:15:00.002
        \t Executed 3 tests, with 1 test skipped and 0 failures (0 unexpected) in 0.004 (0.004) seconds
        ✔ Test run with 7 tests in 1 suite passed after 0.030 seconds.
        ✔ Test run with 2 tests in 1 suite passed after 0.010 seconds.
        """
        let hybridRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: hybrid)
        #expect(hybridRes?.run == 16)
        #expect(hybridRes?.passed == 16)

        // 7. Failing Swift Testing run combined with passing XCTest reports passed < run.
        let hybridFail = """
        Test Suite 'All tests' passed at 2026-12-20 07:15:00.000
        \t Executed 2 tests, with 0 failures (0 unexpected) in 0.002 (0.002) seconds
        ✘ Test "broken" failed after 0.005 seconds with 2 issues.
        ✘ Test run with 4 tests in 1 suite failed after 0.12 seconds with 2 issues.
        """
        let hybridFailRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: hybridFail)
        #expect(hybridFailRes?.run == 6)
        #expect(hybridFailRes?.passed == 5)

        // 8. Zero-test Swift Testing failure combined with passing XCTest never reports passed == run.
        let stZeroFail = """
        Test Suite 'All tests' passed at 2026-12-20 07:15:00.000
        \t Executed 2 tests, with 0 failures (0 unexpected) in 0.002 (0.002) seconds
        ✘ Test run with 0 tests in 0 suites failed after 0.001 seconds with 1 issue.
        """
        let stZeroFailRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: stZeroFail)
        #expect(stZeroFailRes?.run == 2)
        #expect(stZeroFailRes?.passed == 1)

        // 9. Zero tests across both frameworks.
        let bothZero = """
        Test Suite 'All tests' passed at 2026-12-20 07:15:00.000
        \t Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.000) seconds
        ✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.
        """
        let bothZeroRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: bothZero)
        #expect(bothZeroRes?.run == 0)
        #expect(bothZeroRes?.passed == 0)

        // 10. Unrecognized output returns nil.
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: "error: build failed") == nil)

        // 11. Disabled-only Swift Testing reports (0, 0) (Codex R10-F1).
        let disabledOnly = """
        Test Suite 'All tests' started at 2026-12-20 11:50:53.399.
        Test Suite 'All tests' passed at 2026-12-20 11:50:53.401.
        \t Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.002) seconds
        ◇ Test run started.
        ➜ Test off() skipped: "deliberate"
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let disabledOnlyRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: disabledOnly)
        #expect(disabledOnlyRes?.run == 0)
        #expect(disabledOnlyRes?.passed == 0)

        // 12. Partially disabled Swift Testing subtracts skipped tests (Codex R10-F1).
        let partialDisabled = """
        ◇ Test functioning() started.
        ➜ Test off() skipped: "deliberate"
        ✔ Test functioning() passed after 0.001 seconds.
        ✔ Test run with 2 tests in 0 suites passed after 0.001 seconds.
        """
        let partialDisabledRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: partialDisabled)
        #expect(partialDisabledRes?.run == 1)
        #expect(partialDisabledRes?.passed == 1)

        // 13. Passing Swift Testing with known issue is accepted (Claude R10-F1 / Codex R10-F2).
        let knownIssueOnly = """
        ━ Test knownIssue() passed after 0.001 seconds with 1 known issue.
        ━ Test run with 1 test in 0 suites passed after 0.001 seconds with 1 known issue.
        """
        let knownIssueRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: knownIssueOnly)
        #expect(knownIssueRes?.run == 1)
        #expect(knownIssueRes?.passed == 1)

        // 14. Mixed XCTest + Swift Testing with known issue and real failure (Codex R10-F2 / Claude R10-F1).
        let mixedKnown = """
        Test Suite 'All tests' started at 2026-12-20 11:51:03.842.
        Test Suite 'All tests' passed at 2026-12-20 11:51:03.844.
        \t Executed 1 test, with 0 failures (0 unexpected) in 0.000 (0.002) seconds
        ━ Test knownIssue() passed after 0.001 seconds with 1 known issue.
        ✘ Test twoIssues() failed after 0.001 seconds with 2 issues.
        ✘ Test run with 2 tests in 0 suites failed after 0.001 seconds with 3 issues (including 1 known issue).
        Note: Some test targets reported failures:
          - Verify (Swift Testing)
        """
        let mixedKnownRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: mixedKnown)
        #expect(mixedKnownRes?.run == 3)
        #expect(mixedKnownRes?.passed == 2)

        // 15. Mixed XCTest (with skip) + Swift Testing (with skip, known issue, and real failure).
        let mixedFull = """
        Test Suite 'All tests' started at 2026-12-20 11:50:17.458.
        Test Suite 'All tests' passed at 2026-12-20 11:50:17.461.
        \t Executed 2 tests, with 1 test skipped and 0 failures (0 unexpected) in 0.001 (0.003) seconds
        ➜ Test off() skipped: "deliberate"
        ✔ Test functioning() passed after 0.001 seconds.
        ━ Test knownIssue() passed after 0.001 seconds with 1 known issue.
        ✘ Test twoIssues() failed after 0.001 seconds with 2 issues.
        ✘ Test run with 4 tests in 0 suites failed after 0.001 seconds with 3 issues (including 1 known issue).
        Note: Some test targets reported failures:
          - Verify (Swift Testing)
        """
        let mixedFullRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: mixedFull)
        #expect(mixedFullRes?.run == 4)
        #expect(mixedFullRes?.passed == 3)

        // 16. Unquoted Swift Testing failure (Codex R10-F3 / Claude R10-F3).
        let unquotedFail = """
        ✔ Test functioning() passed after 0.001 seconds.
        ✘ Test twoIssues() failed after 0.001 seconds with 2 issues.
        ✘ Test run with 2 tests in 0 suites failed after 0.001 seconds with 2 issues.
        """
        let unquotedFailRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: unquotedFail)
        #expect(unquotedFailRes?.run == 2)
        #expect(unquotedFailRes?.passed == 1)

        // 17. Multi-target Swift Testing failures stay isolated per block (Codex R10-F3 / Claude R10-F3).
        let multiTargetFail = """
        ✘ Test "a" failed after 0.01 seconds with 1 issue.
        ✘ Test run with 3 tests in 1 suite failed after 0.02 seconds with 1 issue.
        ✘ Test "b" failed after 0.01 seconds with 1 issue.
        ✘ Test run with 2 tests in 1 suite failed after 0.03 seconds with 1 issue.
        """
        let multiTargetRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: multiTargetFail)
        #expect(multiTargetRes?.run == 5)
        #expect(multiTargetRes?.passed == 3)

        // 18. Passing test containing "skipped:" and "failed after" in its display name is not misclassified.
        let trickyPassingName = """
        ✔ Test "handles skipped: and failed after 0.1s" passed after 0.001 seconds.
        ✔ Test run with 1 test in 1 suite passed after 0.001 seconds.
        """
        let trickyRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: trickyPassingName)
        #expect(trickyRes?.run == 1)
        #expect(trickyRes?.passed == 1)

        // 19. Crashed XCTest (started without final summary) fails closed (Claude R10-F1).
        let crashedXCTest = """
        Test Suite 'All tests' started at 2026-12-20 11:51:00.000.
        Test Suite 'NestedSuite' passed at 2026-12-20 11:51:00.001.
        \t Executed 2 tests, with 0 failures (0 unexpected) in 0.001 (0.001) seconds
        ✔ Test run with 1 test in 1 suite passed after 0.001 seconds.
        """
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: crashedXCTest) == nil)

        // 20. Unparsed Test run with summary line fails closed.
        let unparsedSummary = """
        ✔ Test run with 1 test in 1 suite passed with unexpected trailing words.
        """
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: unparsedSummary) == nil)

        // 21. SwiftPM target-failure banner cannot be reported as all-passed.
        let bannerFail = """
        ✔ Test run with 1 test in 1 suite passed after 0.001 seconds.
        Note: Some test targets reported failures:
          - CrashedTarget (XCTest)
        """
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: bannerFail) == nil)

        // 22. Integer overflow returns nil instead of trapping (Claude R10-F2).
        let stOverflow = """
        ✔ Test run with 9223372036854775807 tests passed after 0.001 seconds.
        ✔ Test run with 1 test passed after 0.001 seconds.
        """
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: stOverflow) == nil)
        let combinedOverflow = """
        Test Suite 'All tests' started at 2026-12-20 11:51:00.000.
        Test Suite 'All tests' passed at 2026-12-20 11:51:00.001.
        \t Executed 9223372036854775807 tests, with 0 failures (0 unexpected) in 0.001 (0.001) seconds
        ✔ Test run with 1 test passed after 0.001 seconds.
        """
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: combinedOverflow) == nil)
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .pytest, output: "9223372036854775807 passed, 1 failed") == nil)

        // 23. 512 KiB of failed Swift Testing summaries stays linear-time and exact (Claude R10-F3).
        let unit = "✘ Test \"f\" failed after 0.001 seconds with 1 issue.\n✘ Test run with 2 tests in 1 suite failed after 0.001 seconds with 1 issue.\n"
        let repeats = (512 * 1024) / unit.utf8.count
        let huge = String(repeating: unit, count: repeats)
        let clock = ContinuousClock()
        var hugeRes: (run: Int, passed: Int)?
        let elapsed = clock.measure {
            hugeRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: huge)
        }
        #expect(elapsed < .seconds(2))
        #expect(hugeRes?.run == repeats * 2)
        #expect(hugeRes?.passed == repeats)

        // 24. Real Swift 6.4.2 tricky.log WITH startup line reports (1, 1) (Codex R11-F1).
        let realTricky = """
        ◇ Test run started.
        ◇ Test "handles skipped: and failed after 0.1s" started.
        ✔ Test "handles skipped: and failed after 0.1s" passed after 0.001 seconds.
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let realTrickyRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: realTricky)
        #expect(realTrickyRes?.run == 1)
        #expect(realTrickyRes?.passed == 1)

        // 25. Real XCTest Multiple.log counts distinct failed test cases, not assertion failures (Codex R11-F2).
        let realMultiple = """
        Test Suite 'Selected tests' started at 2026-12-20 12:04:17.783.
        Test Suite 'Verify.xctest' started at 2026-12-20 12:04:17.784.
        Test Case '-[Verify.Multiple testGood]' started.
        Test Case '-[Verify.Multiple testGood]' passed (0.000 seconds).
        Test Case '-[Verify.Multiple testMany]' started.
        /tmp/Extra.swift:14: error: -[Verify.Multiple testMany] : XCTAssertEqual failed: ("1") is not equal to ("2")
        /tmp/Extra.swift:14: error: -[Verify.Multiple testMany] : XCTAssertEqual failed: ("2") is not equal to ("3")
        Test Case '-[Verify.Multiple testMany]' failed (0.067 seconds).
        Test Suite 'Selected tests' failed at 2026-12-20 12:04:17.852.
        \t Executed 2 tests, with 2 failures (0 unexpected) in 0.067 (0.069) seconds
        Note: Some test targets reported failures:
          - Verify (XCTest)
        """
        let realMultipleRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: realMultiple)
        #expect(realMultipleRes?.run == 2)
        #expect(realMultipleRes?.passed == 1)
        let bareMultiple = """
        Test Case '-[Verify.Multiple testGood]' passed (0.000 seconds).
        Test Case '-[Verify.Multiple testMany]' failed (0.067 seconds).
        \t Executed 2 tests, with 2 failures (0 unexpected) in 0.067 (0.069) seconds
        """
        let bareMultipleRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: bareMultiple)
        #expect(bareMultipleRes?.run == 2)
        #expect(bareMultipleRes?.passed == 1)

        // 26. Unfinished Swift Testing run and glued SwiftPM failure banner fail closed (Claude R11-F1).
        let unfinishedST = """
        Test Suite 'All tests' started at 2026-12-20 12:05:00.000.
        Test Suite 'All tests' passed at 2026-12-20 12:05:00.001.
        \t Executed 2 tests, with 0 failures (0 unexpected) in 0.001 (0.001) seconds
        ◇ Test run started.
        """
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: unfinishedST) == nil)
        let gluedBanner = """
        Test Suite 'All tests' started at 2026-12-20 12:05:00.000.
        Test Suite 'All tests' passed at 2026-12-20 12:05:00.001.
        \t Executed 2 tests, with 0 failures (0 unexpected) in 0.001 (0.001) seconds
        partialNote: Some test targets reported failures:
          - Verify (Swift Testing)
        """
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: gluedBanner) == nil)

        // 27. 512 KiB whitespace line stays strictly linear-time (Claude R11-F2).
        let spaceLine = "Test a" + String(repeating: " ", count: 512 * 1024) + "x\n✔ Test run with 1 test in 1 suite passed after 0.001 seconds.\n"
        var spaceRes: (run: Int, passed: Int)?
        let spaceElapsed = clock.measure {
            spaceRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: spaceLine)
        }
        #expect(spaceElapsed < .seconds(1))
        #expect(spaceRes?.run == 1)
        #expect(spaceRes?.passed == 1)

        // 28. Cancelled test and disabled-reason spoofing count as 0 run (Claude R11-F3).
        let cancelledST = """
        ◇ Test run started.
        ◇ Test c() started.
        Test c() was cancelled after 0.001 seconds.
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let cancelledRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: cancelledST)
        #expect(cancelledRes?.run == 0)
        #expect(cancelledRes?.passed == 0)
        let spoofSkipUnquoted = """
        ◇ Test run started.
        ➜ Test off() skipped: "it passed after 3 seconds with retries"
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let spoofUnquotedRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: spoofSkipUnquoted)
        #expect(spoofUnquotedRes?.run == 0)
        #expect(spoofUnquotedRes?.passed == 0)
        let spoofSkipQuoted = """
        ◇ Test run started.
        ➜ Test "my test" skipped: "it passed after 3 seconds with retries"
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let spoofQuotedRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: spoofSkipQuoted)
        #expect(spoofQuotedRes?.run == 0)
        #expect(spoofQuotedRes?.passed == 0)

        // 29. Oversized integers fail closed instead of being skipped or zeroed (Claude R11-F4).
        let hugeXCTest = """
        Test Suite 'All tests' started at 2026-12-20 12:05:00.000.
        Test Suite 'All tests' failed at 2026-12-20 12:05:00.001.
        \t Executed 99999999999999999999 tests, with 1 failure (0 unexpected) in 0.001 (0.001) seconds
        ◇ Test run started.
        ✔ Test run with 1 test in 1 suite passed after 0.001 seconds.
        """
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: hugeXCTest) == nil)
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .pytest, output: "1 passed, 99999999999999999999 failed") == nil)

        // 30. Glued Swift Testing / XCTest start markers fail closed (Codex R12-F1 / Claude R12-F1).
        let seq2Repeat = """
        Test Suite 'All tests' started at 2026-12-20 12:17:32.091.
        Test Suite 'All tests' passed at 2026-12-20 12:17:32.093.
        \t Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.002) seconds
        Test Suite 'All tests' started at 2026-12-20 12:17:32.167.
        Test Suite 'All tests' passed at 2026-12-20 12:17:32.168.
        \t Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.002) seconds
        ◇ Test run started.
        ↳ Testing Library Version: 2403
        ↳ Target Platform: arm64e-apple-macos14.0
        ◇ Test happy() started.
        ✔ Test happy() passed after 0.001 seconds.
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        ok◇ Test run started.
        ↳ Testing Library Version: 2403
        ↳ Target Platform: arm64e-apple-macos14.0
        ◇ Test unhappy() started.
        ✘ Test unhappy() recorded an issue at Sample.swift:3:36: Issue recorded
        ↳ Fail
        """
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: seq2Repeat) == nil)
        let gluedSTStart = """
        Test Suite 'All tests' started at 2026-12-20 12:17:32.091.
        Test Suite 'All tests' passed at 2026-12-20 12:17:32.093.
        \t Executed 2 tests, with 0 failures (0 unexpected) in 0.001 (0.002) seconds
        loading...◇ Test run started.
        """
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: gluedSTStart) == nil)
        let gluedXCStart = """
        Test Suite 'All tests' started at 2026-12-20 12:17:32.091.
        Test Suite 'All tests' passed at 2026-12-20 12:17:32.093.
        \t Executed 1 test, with 0 failures (0 unexpected) in 0.001 (0.001) seconds
        okTest Suite 'All tests' started at 2026-12-20 12:17:32.100.
        """
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: gluedXCStart) == nil)

        // 31. Parameterized Swift Testing failures and cancellations count accurately (Codex R12-F2 / Claude R12-F3).
        let mixLog = """
        ◇ Test run started.
        ↳ Testing Library Version: 2403
        ↳ Target Platform: arm64e-apple-macos14.0
        ◇ Suite Mix started.
        ◇ Test good() started.
        ◇ Test values(_:) started.
        ✔ Test good() passed after 0.001 seconds.
        ◇ Test case passing 1 argument input → 2 to values(_:) started.
        ◇ Test case passing 1 argument input → 1 to values(_:) started.
        ✘ Test values(_:) recorded an issue with 1 argument input → 1 at Probe.swift:5:55: Expectation failed: input == 0
        ↳ input == 0 → false
        ↳   input → 1
        ✘ Test values(_:) recorded an issue with 1 argument input → 2 at Probe.swift:5:55: Expectation failed: input == 0
        ↳ input == 0 → false
        ↳   input → 2
        ✘ Test values(_:) with 2 test cases failed after 0.001 seconds with 2 issues.
        ✘ Suite Mix failed after 0.001 seconds with 2 issues.
        ✘ Test run with 2 tests in 1 suite failed after 0.001 seconds with 2 issues.
        Note: Some test targets reported failures:
          - Probe (Swift Testing)
        """
        let mixRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: mixLog)
        #expect(mixRes?.run == 2)
        #expect(mixRes?.passed == 1)
        let paramThreeTests = """
        ◇ Test run started.
        ✔ Test good() passed after 0.001 seconds.
        ✘ Test plain() failed after 0.001 seconds with 1 issue.
        ✘ Test p(x:) with 3 test cases failed after 0.001 seconds with 3 issues.
        ✘ Test run with 3 tests in 1 suite failed after 0.001 seconds with 4 issues.
        """
        let paramThreeRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: paramThreeTests)
        #expect(paramThreeRes?.run == 3)
        #expect(paramThreeRes?.passed == 1)
        let paramCancelled = """
        ◇ Test run started.
        ◇ Test c(x:) with 2 test cases was cancelled after 0.001 seconds.
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let paramCancelRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: paramCancelled)
        #expect(paramCancelRes?.run == 0)
        #expect(paramCancelRes?.passed == 0)

        // 32. Multiline quoted disabled and failing Swift Testing names (Codex R12-F3).
        let disabledLog = """
        ◇ Test run started.
        ↳ Testing Library Version: 2403
        ↳ Target Platform: arm64e-apple-macos14.0
        ◇ Suite Disabled started.
        ➜ Test "reads the first line
        and the second line" skipped: "pending"
        ✔ Suite Disabled passed after 0.001 seconds.
        ✔ Test run with 1 test in 1 suite passed after 0.001 seconds.
        """
        let disabledMultiRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: disabledLog)
        #expect(disabledMultiRes?.run == 0)
        #expect(disabledMultiRes?.passed == 0)
        let multiLineFail = """
        ◇ Test run started.
        ✔ Test ok() passed after 0.001 seconds.
        ✘ Test "reads line 1
        and line 2" failed after 0.001 seconds with 1 issue.
        ✘ Test run with 2 tests in 1 suite failed after 0.001 seconds with 1 issue.
        """
        let multiFailRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: multiLineFail)
        #expect(multiFailRes?.run == 2)
        #expect(multiFailRes?.passed == 1)

        // 33. Node test reads the last summary block, not printed fake output (Claude R12-F2).
        let nodeFakeBeforeFail = """
        ℹ tests 4
        ℹ pass 4
        ✖ failing test (1.0ms)
        ℹ tests 1
        ℹ suites 0
        ℹ pass 0
        ℹ fail 1
        ℹ cancelled 0
        ℹ skipped 0
        ℹ todo 0
        ℹ duration_ms 12.345
        """
        let nodeFailRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .nodeTest, output: nodeFakeBeforeFail)
        #expect(nodeFailRes?.run == 1)
        #expect(nodeFailRes?.passed == 0)
        let nodeFakeBeforeSkip = """
        ℹ tests 4
        ℹ pass 4
        ﹣ skipped test (0.1ms)
        ℹ tests 1
        ℹ suites 0
        ℹ pass 0
        ℹ fail 0
        ℹ cancelled 0
        ℹ skipped 1
        ℹ todo 0
        ℹ duration_ms 9.876
        """
        let nodeSkipRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .nodeTest, output: nodeFakeBeforeSkip)
        #expect(nodeSkipRes?.run == 0)
        #expect(nodeSkipRes?.passed == 0)
        let nodeMinimal = "ℹ tests 3\nℹ pass 3\n"
        let nodeMinRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .nodeTest, output: nodeMinimal)
        #expect(nodeMinRes?.run == 3)
        #expect(nodeMinRes?.passed == 3)

        // 34. Pytest reads the last summary bar and stays linear on 512 KiB of digits (Claude R12-F2 / R12-F4).
        let pytestFakeBeforeSummary = """
        5 passed, 0 failed, 0 errors
        === 1 failed, 1 passed in 0.03s ===
        """
        let pytestRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .pytest, output: pytestFakeBeforeSummary)
        #expect(pytestRes?.run == 2)
        #expect(pytestRes?.passed == 1)
        let pytestDigits = String(repeating: "1", count: 512 * 1024) + " passed"
        var pytestDigitRes: (run: Int, passed: Int)?
        let pytestElapsed = clock.measure {
            pytestDigitRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .pytest, output: pytestDigits)
        }
        #expect(pytestElapsed < .seconds(1))
        #expect(pytestDigitRes == nil)

        // 35. Embedded quoted verdict, spoofed skip reason, and glued cancelled marker (Claude R12-F5).
        let embeddedPassed = """
        ◇ Test run started.
        ➜ Test "a" passed after "b" skipped: "deliberate"
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let embeddedRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: embeddedPassed)
        #expect(embeddedRes?.run == 0)
        #expect(embeddedRes?.passed == 0)
        let spoofCompleteAfter = """
        ◇ Test run started.
        ➜ Test "a" passed after 0.1 seconds. "b" skipped: "deliberate"
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let spoofCompleteRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: spoofCompleteAfter)
        #expect(spoofCompleteRes?.run == 0)
        #expect(spoofCompleteRes?.passed == 0)
        let gluedCancelled = """
        ◇ Test run started.
        partial➜ Test c() was cancelled after 0.001 seconds.
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let gluedCancelRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: gluedCancelled)
        #expect(gluedCancelRes?.run == 0)
        #expect(gluedCancelRes?.passed == 0)

        // 36. Quoted skip reasons cannot override skip status (Codex R13-F1 / Claude R13-F4a).
        let skipAliasReason = """
        ◇ Test run started.
        ➜ Test "disabled" skipped: "The alias "bob" recorded an issue yesterday"
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let skipAliasRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: skipAliasReason)
        #expect(skipAliasRes?.run == 0)
        #expect(skipAliasRes?.passed == 0)
        let skipIssueReason = """
        ◇ Test run started.
        ➜ Test "x" skipped: "see "foo" recorded an issue"
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let skipIssueRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: skipIssueReason)
        #expect(skipIssueRes?.run == 0)
        #expect(skipIssueRes?.passed == 0)
        let skipNameIssue = """
        ◇ Test run started.
        ➜ Test "a" recorded an issue" skipped.
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let skipNameIssueRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: skipNameIssue)
        #expect(skipNameIssueRes?.run == 0)
        #expect(skipNameIssueRes?.passed == 0)
        let passNameSkip = """
        ◇ Test run started.
        ✔ Test "foo" skipped: "bar" passed after 0.001 seconds.
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let passNameSkipRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: passNameSkip)
        #expect(passNameSkipRes?.run == 1)
        #expect(passNameSkipRes?.passed == 1)

        // 37. Cancellations with quoted reasons count as skipped (Claude R13-F1).
        let cancelReason = """
        ◇ Test run started.
        ➜ Test c() was cancelled after 0.001 seconds: "tool missing"
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let cancelReasonRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: cancelReason)
        #expect(cancelReasonRes?.run == 0)
        #expect(cancelReasonRes?.passed == 0)
        let cancelReasonQuoted = """
        ◇ Test run started.
        ➜ Test "my name" was cancelled after 0.001 seconds: "tool missing"
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let cancelQuotedRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: cancelReasonQuoted)
        #expect(cancelQuotedRes?.run == 0)
        #expect(cancelQuotedRes?.passed == 0)
        let cancelNestedQuotes = """
        ◇ Test run started.
        ◇ Test "say "hi" was cancelled" started.
        ➜ Test "say "hi" was cancelled" was cancelled after 0.001 seconds: "a "b" c"
        ✔ Test run with 1 test in 1 suite passed after 0.001 seconds.
        """
        let cancelNestedRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: cancelNestedQuotes)
        #expect(cancelNestedRes?.run == 0)
        #expect(cancelNestedRes?.passed == 0)
        let cancelMixed = """
        ◇ Test run started.
        ↳ Testing Library Version: 2403
        ↳ Target Platform: arm64e-apple-macos14.0
        ◇ Suite CancelMixed started.
        ◇ Test good() started.
        ◇ Test "named" started.
        ◇ Test c() started.
        ✔ Test good() passed after 0.001 seconds.
        ◇ Test case passing 1 argument x → 1 to "named" started.
        ✔ Test "named" with 1 test case passed after 0.001 seconds.
        ➜ Test c() was cancelled after 0.001 seconds: "tool missing"
        ✔ Suite CancelMixed passed after 0.001 seconds.
        ✔ Test run with 3 tests in 1 suite passed after 0.001 seconds.
        """
        let cancelMixedRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: cancelMixed)
        #expect(cancelMixedRes?.run == 2)
        #expect(cancelMixedRes?.passed == 2)

        // 38. Multiline disabled names with Test/Suite lines, 65 lines, >64 KiB, unclosed, and multiline fail (Codex R13-F2 / Claude R13-F4c).
        let multiTestLine = """
        ◇ Test run started.
        ➜ Test "first line
        Test something else" skipped: "waiting"
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let multiTestRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: multiTestLine)
        #expect(multiTestRes?.run == 0)
        #expect(multiTestRes?.passed == 0)
        let multiSuiteLine = """
        ◇ Test run started.
        ➜ Test "first line
        Suite results" skipped: "waiting"
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let multiSuiteRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: multiSuiteLine)
        #expect(multiSuiteRes?.run == 0)
        #expect(multiSuiteRes?.passed == 0)
        let multi65 = "◇ Test run started.\n➜ Test \"first\n" + String(repeating: "line\n", count: 65) + "last\" skipped: \"pending\"\n✔ Test run with 1 test in 0 suites passed after 0.001 seconds.\n"
        let multi65Res = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: multi65)
        #expect(multi65Res?.run == 0)
        #expect(multi65Res?.passed == 0)
        let multi70K = "◇ Test run started.\n➜ Test \"first\n" + String(repeating: "a", count: 70 * 1024) + "\" skipped: \"pending\"\n✔ Test run with 1 test in 0 suites passed after 0.001 seconds.\n"
        let multi70KRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: multi70K)
        #expect(multi70KRes?.run == 0)
        #expect(multi70KRes?.passed == 0)
        let unclosedQuoted = """
        ◇ Test run started.
        ➜ Test "broken
        ✔ Test ok() passed after 0.001 seconds.
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: unclosedQuoted) == nil)
        let multiFailNormal = """
        ◇ Test run started.
        ◇ Test normal() started.
        ◇ Test "first line
        and more" started.
        ✔ Test normal() passed after 0.001 seconds.
        ✘ Test "first line
        and more" recorded an issue at Example.swift:7:62: Issue recorded
        ↳ one
        ✘ Test "first line
        and more" recorded an issue at Example.swift:7:83: Issue recorded
        ↳ two
        ✘ Test "first line
        and more" failed after 0.001 seconds with 2 issues.
        ✘ Test run with 2 tests in 0 suites failed after 0.001 seconds with 2 issues.
        Note: Some test targets reported failures:
          - Examples (Swift Testing)
        """
        let multiFailNormalRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: multiFailNormal)
        #expect(multiFailNormalRes?.run == 2)
        #expect(multiFailNormalRes?.passed == 1)

        // 39. Pytest quiet-mode summaries win in output order over earlier printed bars (Codex R13-F3 / Claude R13-F3).
        let pyQuietSkipped = """
        === 9 passed in 0.01s ===
        s
        1 skipped in 0.00s
        """
        let pyQuietSkipRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .pytest, output: pyQuietSkipped)
        #expect(pyQuietSkipRes?.run == 0)
        #expect(pyQuietSkipRes?.passed == 0)
        let pyQuietFailed = """
        === 9 passed in 0.01s ===
        F
        === FAILURES ===
        1 failed in 0.01s
        """
        let pyQuietFailRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .pytest, output: pyQuietFailed)
        #expect(pyQuietFailRes?.run == 1)
        #expect(pyQuietFailRes?.passed == 0)
        let pyQuietBarVsBare = """
        === 1 passed in 0.01s ===
        1 failed in 0.05s
        """
        let pyBarVsBareRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .pytest, output: pyQuietBarVsBare)
        #expect(pyBarVsBareRes?.run == 1)
        #expect(pyBarVsBareRes?.passed == 0)
        let pyDeselected = "======================= 1 failed, 4 deselected in 0.02s ========================\n"
        let pyDeselRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .pytest, output: pyDeselected)
        #expect(pyDeselRes?.run == 1)
        #expect(pyDeselRes?.passed == 0)

        // 40. Node failure details indented under failing tests never override column-0 summary (Codex R13-F4 / Claude R13-F2).
        let nodeSpecIndented = """
        ✖ check (0.323167ms)
        ℹ tests 1
        ℹ suites 0
        ℹ pass 0
        ℹ fail 1
        ℹ cancelled 0
        ℹ skipped 0
        ℹ todo 0
        ℹ duration_ms 51.164584

        ✖ failing tests:

        test at nodeError.test.mjs:2:1
        ✖ check (0.323167ms)
          Error: expected failure
          ℹ tests 4
          ℹ pass 4
          end
        """
        let nodeSpecRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .nodeTest, output: nodeSpecIndented)
        #expect(nodeSpecRes?.run == 1)
        #expect(nodeSpecRes?.passed == 0)
        let nodeTapIndented = """
        # tests 1
        # suites 0
        # pass 0
        # fail 1
        # cancelled 0
        # skipped 0
        # todo 0
        # duration_ms 51.164584
          # tests 4
          # pass 4
        """
        let nodeTapRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .nodeTest, output: nodeTapIndented)
        #expect(nodeTapRes?.run == 1)
        #expect(nodeTapRes?.passed == 0)

        // 41. Ordinary display names containing "Test run with" pass while glued summaries fail closed (Codex R13-F5 / Claude R13-F5).
        let nameRunWithSpaces = """
        ◇ Test run started.
        ◇ Test "Test run with spaces" started.
        ✔ Test "Test run with spaces" passed after 0.001 seconds.
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let nameSpacesRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: nameRunWithSpaces)
        #expect(nameSpacesRes?.run == 1)
        #expect(nameSpacesRes?.passed == 1)
        let nameRunWithNoNet = """
        ◇ Test run started.
        ◇ Test "Test run with no network" started.
        ✔ Test "Test run with no network" passed after 0.001 seconds.
        ✔ Test run with 1 test in 1 suite passed after 0.001 seconds.
        """
        let nameNoNetRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: nameRunWithNoNet)
        #expect(nameNoNetRes?.run == 1)
        #expect(nameNoNetRes?.passed == 1)
        let nameRunWithTwo = """
        ◇ Test run started.
        ◇ Test "Test run with 2 tests" started.
        ✔ Test "Test run with 2 tests" passed after 0.001 seconds.
        ✔ Test run with 1 test in 1 suite passed after 0.001 seconds.
        """
        let nameTwoRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: nameRunWithTwo)
        #expect(nameTwoRes?.run == 1)
        #expect(nameTwoRes?.passed == 1)
        let gluedSummaryFail = "ok✔ Test run with 1 test in 0 suites failed after 0.001 seconds.\n"
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: gluedSummaryFail) == nil)

        // 42. Glued markers reconcile against explicit icon counts (Codex R13-F6 / Claude R13-F4b).
        let messageLog = """
        ◇ Test run started.
        ◇ Test message() started.
        example ➜ Test off() skipped: "pending"
        ✔ Test message() passed after 0.001 seconds.
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        let messageRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: messageLog)
        #expect(messageRes?.run == 1)
        #expect(messageRes?.passed == 1)
        let cancelGluedTest = """
        ◇ Test run started.
        Test partial ➜ Test c() was cancelled after 0.001 seconds.
        ✔ Test run with 1 test in 1 suite passed after 0.001 seconds.
        """
        let cancelGluedTestRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: cancelGluedTest)
        #expect(cancelGluedTestRes?.run == 0)
        #expect(cancelGluedTestRes?.passed == 0)
        let printBeforeEnd = """
        ◇ Test run started.
        ◇ Test c() started.
        tail✔ Test c() passed after 0.001 seconds.
        ✔ Test run with 1 test in 1 suite passed after 0.001 seconds.
        """
        let printBeforeEndRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: printBeforeEnd)
        #expect(printBeforeEndRes?.run == 1)
        #expect(printBeforeEndRes?.passed == 1)
        let ambiguousGluedMix = """
        ◇ Test run started.
        partial➜ Test a() skipped: "pending"
        tail✔ Test b() passed after 0.001 seconds.
        ✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
        """
        #expect(FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: ambiguousGluedMix) == nil)

        // 43. WarnThenPrint, IssueText, and 512 KiB unclosed quoted test names stay accurate and fast.
        let warnThenPrint = """
        ◇ Test run started.
        ◇ Test "w" started.
        ⚠︎ Test "w" recorded a warning at P.swift:20:65: Issue recorded
        ↳ careful
        ✔ Test "w" passed after 0.001 seconds with 1 warning.
        ✔ Suite WarnThenPrint passed after 0.001 seconds with 1 warning.
        ✔ Test run with 1 test in 1 suite passed after 0.001 seconds with 1 warning.
        """
        let warnRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: warnThenPrint)
        #expect(warnRes?.run == 1)
        #expect(warnRes?.passed == 1)
        let issueTextLog = """
        ◇ Test run started.
        ◇ Test "known" started.
        ━ Test "known" recorded a known issue at P.swift:17:82: Issue recorded
        ↳ log said "b" skipped: offline
        ━ Test "known" passed after 0.001 seconds with 1 known issue.
        ━ Suite IssueText passed after 0.001 seconds with 1 known issue.
        ━ Test run with 1 test in 1 suite passed after 0.001 seconds with 1 known issue.
        """
        let issueTextRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: issueTextLog)
        #expect(issueTextRes?.run == 1)
        #expect(issueTextRes?.passed == 1)
        let unclosedUnit = "➜ Test \"x\n"
        let hugeUnclosed = "◇ Test run started.\n" + String(repeating: unclosedUnit, count: (512 * 1024) / unclosedUnit.utf8.count) + "✔ Test run with 1 test in 0 suites passed after 0.001 seconds.\n"
        var unclosedRes: (run: Int, passed: Int)?
        let unclosedElapsed = clock.measure {
            unclosedRes = FactoryRegisteredTestRunnerPolicy.parseCounts(runnerId: .swiftTest, output: hugeUnclosed)
        }
        #expect(unclosedElapsed < .seconds(1))
        #expect(unclosedRes == nil)
    }

    private actor ApprovalPauseHelper: FactoryJobHelperBridging {
        let nextNetwork: String
        let nextRequiresHost: Bool
        let nextChargeableRoute: String
        let nextRequiresMetered: Bool
        let claimNetwork: String
        let claimRequiresHost: Bool
        let claimChargeableRoute: String
        let claimRequiresMetered: Bool
        let workDirPath: String
        let onClaim: (@Sendable () async -> Void)?
        let nextEndedTransition: (status: EngineHelperFactoryJobStatus, revision: Int)?

        var revisions: [String: Int] = [:]
        var statuses: [String: EngineHelperFactoryJobStatus] = [:]
        var claimCount = 0
        var recordCalls: [(status: EngineHelperFactoryPhaseRecordStatus, failure: String?)] = []
        var stopCalls: [(String, Int)] = []

        init(nextNetwork: String,
             nextRequiresHost: Bool,
             nextChargeableRoute: String,
             nextRequiresMetered: Bool,
             claimNetwork: String? = nil,
             claimRequiresHost: Bool? = nil,
             claimChargeableRoute: String? = nil,
             claimRequiresMetered: Bool? = nil,
             workDirPath: String,
             onClaim: (@Sendable () async -> Void)? = nil,
             nextEndedTransition: (status: EngineHelperFactoryJobStatus, revision: Int)? = nil) {
            self.nextNetwork = nextNetwork
            self.nextRequiresHost = nextRequiresHost
            self.nextChargeableRoute = nextChargeableRoute
            self.nextRequiresMetered = nextRequiresMetered
            self.claimNetwork = claimNetwork ?? nextNetwork
            self.claimRequiresHost = claimRequiresHost ?? nextRequiresHost
            self.claimChargeableRoute = claimChargeableRoute ?? nextChargeableRoute
            self.claimRequiresMetered = claimRequiresMetered ?? nextRequiresMetered
            self.workDirPath = workDirPath
            self.onClaim = onClaim
            self.nextEndedTransition = nextEndedTransition
        }

        private func planJSON(jobId: String, rev: Int, network: String, requiresHost: Bool, route: String, requiresMetered: Bool) -> String {
            """
            {
              "jobId": "\(jobId)",
              "phase": "build",
              "attempt": 1,
              "planRevision": \(rev),
              "workOrderDigest": "\(String(repeating: "b", count: 64))",
              "deadlineAt": "2030-01-01T00:00:00.000Z",
              "role": "builder",
              "seat": { "seatName": "claude", "providerId": "claude", "modelId": "claude-test" },
              "prompt": "build it",
              "test": null,
              "spend": { "providerId": "claude", "chargeableRoute": "\(route)", "callCeiling": 1 },
              "fencePlan": {
                "snapshotId": "\(FencedAgentLauncher.factorySnapshotId(jobId: jobId, phase: "build", attempt: 1))",
                "worker": "agent",
                "tool": "claude",
                "writable": true,
                "workDir": "\(workDirPath)",
                "readOnly": [],
                "needsScratchDir": false,
                "network": "\(network)",
                "denySubprocessExec": false,
                "requiresProviderHostApproval": \(requiresHost),
                "requiresMeteredSpendConfirmation": \(requiresMetered)
              }
            }
            """
        }

        func startJob(jobId: String, expectedRevision: Int, workOrderDigest: String, stagingRoot: String) async throws -> EngineHelperFactoryStartReply {
            let nextRev = expectedRevision + 1
            revisions[jobId] = nextRev
            statuses[jobId] = .running
            let json = """
            {
              "jobId": "\(jobId)",
              "status": "running",
              "jobRevision": \(nextRev),
              "failure": null,
              "recorded": true,
              "runsUpdated": true,
              "reservationReleased": false,
              "cleanupPending": false,
              "coordinationPending": false,
              "ledgerPending": false,
              "decisionId": "dec-pause-start",
              "plan": \(planJSON(jobId: jobId, rev: nextRev, network: nextNetwork, requiresHost: nextRequiresHost, route: nextChargeableRoute, requiresMetered: nextRequiresMetered))
            }
            """
            return try JSONDecoder().decode(EngineHelperFactoryStartReply.self, from: Data(json.utf8))
        }

        func nextStep(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryNextReply {
            if let ended = nextEndedTransition {
                let json = """
                {
                  "kind": "ended",
                  "jobId": "\(jobId)",
                  "status": "\(ended.status.rawValue)",
                  "jobRevision": \(ended.revision),
                  "failure": null,
                  "recorded": true,
                  "runsUpdated": true,
                  "reservationReleased": true,
                  "cleanupPending": false,
                  "coordinationPending": false,
                  "ledgerPending": false,
                  "approval": null
                }
                """
                return try JSONDecoder().decode(EngineHelperFactoryNextReply.self, from: Data(json.utf8))
            }
            let rev = revisions[jobId] ?? expectedRevision
            let json = """
            {
              "kind": "phase",
              "jobId": "\(jobId)",
              "jobRevision": \(rev),
              "plan": \(planJSON(jobId: jobId, rev: rev, network: nextNetwork, requiresHost: nextRequiresHost, route: nextChargeableRoute, requiresMetered: nextRequiresMetered))
            }
            """
            return try JSONDecoder().decode(EngineHelperFactoryNextReply.self, from: Data(json.utf8))
        }

        func claimPhase(jobId: String, expectedRevision: Int, phase: String, attempt: Int, planRevision: Int, coordinatorPid: Int) async throws -> EngineHelperFactoryPhaseClaimReply {
            claimCount += 1
            let nextRev = expectedRevision + 1
            revisions[jobId] = nextRev
            statuses[jobId] = .running
            if let onClaim { await onClaim() }
            let json = """
            {
              "jobId": "\(jobId)",
              "jobRevision": \(nextRev),
              "recorded": true,
              "workersRegistered": false,
              "authorization": {
                "authorizationId": "auth-\(jobId)-\(claimCount)",
                "jobId": "\(jobId)",
                "phase": "\(phase)",
                "attempt": \(attempt),
                "providerId": "claude",
                "chargeableRoute": "\(claimChargeableRoute)",
                "callCeiling": 1,
                "consumedAt": "2026-12-20T00:00:00.000Z"
              },
              "plan": \(planJSON(jobId: jobId, rev: planRevision, network: claimNetwork, requiresHost: claimRequiresHost, route: claimChargeableRoute, requiresMetered: claimRequiresMetered))
            }
            """
            return try JSONDecoder().decode(EngineHelperFactoryPhaseClaimReply.self, from: Data(json.utf8))
        }

        func registerWorkers(jobId: String, expectedRevision: Int, phase: String, attempt: Int, planRevision: Int, coordinatorPid: Int, workerPids: [Int]) async throws -> EngineHelperFactoryPhaseClaimReply {
            let json = """
            {"jobId":"\(jobId)","jobRevision":\(expectedRevision),"recorded":false,"workersRegistered":true,"authorization":null,"plan":null}
            """
            return try JSONDecoder().decode(EngineHelperFactoryPhaseClaimReply.self, from: Data(json.utf8))
        }

        func recordPhase(jobId: String, expectedRevision: Int, phase: String, attempt: Int, status: EngineHelperFactoryPhaseRecordStatus, failureCode: String?, findings: [EngineHelperFactoryFinding]?, disputes: [EngineHelperFactoryDispute]?, testsRun: Int?, testsPassed: Int?, summary: String?) async throws -> EngineHelperFactoryPhaseRecordReply {
            recordCalls.append((status: status, failure: failureCode))
            let nextRev = expectedRevision + 1
            revisions[jobId] = nextRev
            let resulting: EngineHelperFactoryJobStatus = (status == .unknown) ? .unknown : .running
            statuses[jobId] = resulting
            let json = """
            {"jobId":"\(jobId)","status":"\(resulting.rawValue)","jobRevision":\(nextRev),"failure":null,"recorded":true,"runsUpdated":true,"reservationReleased":\(resulting != .running),"cleanupPending":false,"coordinationPending":false,"ledgerPending":false,"approval":null}
            """
            return try JSONDecoder().decode(EngineHelperFactoryPhaseRecordReply.self, from: Data(json.utf8))
        }

        func stopJob(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryTransition {
            stopCalls.append((jobId, expectedRevision))
            let currentRev = revisions[jobId] ?? expectedRevision
            guard currentRev == expectedRevision else {
                throw EngineHelperV5Error.refused(reason: "revision-conflict", operation: "factory.stop", details: nil)
            }
            let nextRev = currentRev + 1
            revisions[jobId] = nextRev
            statuses[jobId] = .stopped
            let json = """
            {"jobId":"\(jobId)","status":"stopped","jobRevision":\(nextRev),"failure":null,"recorded":true,"runsUpdated":true,"reservationReleased":true,"cleanupPending":false,"coordinationPending":false,"ledgerPending":false}
            """
            return try JSONDecoder().decode(EngineHelperFactoryTransition.self, from: Data(json.utf8))
        }

        func reconcile() async throws -> EngineHelperFactoryReconcileReply {
            try JSONDecoder().decode(EngineHelperFactoryReconcileReply.self, from: Data(#"{"factory":"ready","reconciled":[],"activeJobs":[],"problems":[],"ledgerPending":[],"isLedgerReadable":true,"truncated":false}"#.utf8))
        }

        func beginExport(jobId: String, expectedRevision: Int, decisionId: String) async throws -> EngineHelperFactoryExportBeginReply {
            throw EngineHelperError.refused("not-used")
        }

        func getExportFiles(jobId: String, afterCursor: String?, limit: Int?) async throws -> EngineHelperFactoryExportFilesReply {
            throw EngineHelperError.refused("not-used")
        }

        func finishExport(jobId: String, expectedRevision: Int, exportAttemptId: String, claimId: String, outcome: EngineHelperFactoryExportOutcome, destinationManifestDigest: String?) async throws -> EngineHelperFactoryExportFinishReply {
            throw EngineHelperError.refused("not-used")
        }
    }

    @Test("Missing provider-host approval or metered-spend confirmation pauses running build without settling unknown (Codex PR #388 P1 4991857944)")
    func missingLaunchApprovalsPreservePausedRunningBuild() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fjc-p1-pause-\(UUID().uuidString)", isDirectory: true)
        let workDir = base.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let cli = FactoryBuilderCLILanePolicy.defaultVerified(claudeBinary: "/bin/echo", codexBinary: "/bin/echo")

        // 1. Pre-claim pause on missing provider-host approval -> resume after approval.
        do {
            let helper = ApprovalPauseHelper(
                nextNetwork: "proxy", nextRequiresHost: true,
                nextChargeableRoute: "subscription", nextRequiresMetered: false,
                workDirPath: workDir.path
            )
            let spawner = RecordingSpawner()
            await spawner.configure(emitPgid: nil, waitForCancel: false)
            let approvals = ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals-1.json"))
            let metered = MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter())
            let spend = FactoryPhaseSpendRegistry()
            let launcher = FencedAgentLauncher(
                helper: StubFenceHelper(), spawner: spawner, hostApprovals: approvals, meteredSpend: metered,
                workspaceCenter: NotificationCenter(), home: "/Users/invented-home",
                factorySpendRegistry: spend, runtimeDirResolver: { _, _ in [] }
            )
            let coord = FactoryJobCoordinator(
                helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
                strictProxyTargets: [RoomAllowedProxyTarget(host: "127.0.0.1", port: 9)],
                stagingRoot: base.appendingPathComponent("staging-1").path,
                scratchParent: base.appendingPathComponent("scratch-1"),
                workspaceCenter: NotificationCenter()
            )
            let started = try await coord.startAndRunSinglePhase(jobId: "job-host-1", expectedRevision: 0, workOrderDigest: String(repeating: "b", count: 64))
            #expect(started.jobRevision == 1)

            do {
                _ = try await coord.claimAndExecutePhase(jobId: "job-host-1", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
                Issue.record("Expected providerHostNotApproved")
            } catch FencedAgentLaunchError.providerHostNotApproved(let providerId, let host) {
                #expect(providerId == "claude")
                #expect(host == "api.anthropic.com")
            }
            #expect(await helper.claimCount == 0)
            #expect(await helper.recordCalls.isEmpty)
            #expect(await coord.currentActiveJobId == "job-host-1")

            do {
                _ = try await coord.claimAndExecutePhase(jobId: "job-other", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
                Issue.record("Expected jobAlreadyActive")
            } catch let err as FactoryCoordinatorError {
                #expect(err == .jobAlreadyActive("job-host-1"))
            }

            try approvals.approve(providerId: "claude", host: "api.anthropic.com")
            _ = try await coord.claimAndExecutePhase(jobId: "job-host-1", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
            #expect(await helper.claimCount == 1)
            #expect(await spawner.specs.count == 1)
            #expect(await helper.recordCalls.isEmpty)
        }

        // 2. Pre-claim pause on missing metered-spend confirmation -> Stop Build transitions cleanly to stopped.
        do {
            let helper = ApprovalPauseHelper(
                nextNetwork: "proxy", nextRequiresHost: true,
                nextChargeableRoute: "metered", nextRequiresMetered: true,
                workDirPath: workDir.path
            )
            let spawner = RecordingSpawner()
            let approvals = ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals-2.json"))
            try approvals.approve(providerId: "claude", host: "api.anthropic.com")
            let metered = MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter())
            let spend = FactoryPhaseSpendRegistry()
            let launcher = FencedAgentLauncher(
                helper: StubFenceHelper(), spawner: spawner, hostApprovals: approvals, meteredSpend: metered,
                workspaceCenter: NotificationCenter(), home: "/Users/invented-home",
                factorySpendRegistry: spend, runtimeDirResolver: { _, _ in [] }
            )
            let coord = FactoryJobCoordinator(
                helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
                strictProxyTargets: [RoomAllowedProxyTarget(host: "127.0.0.1", port: 9)],
                stagingRoot: base.appendingPathComponent("staging-2").path,
                scratchParent: base.appendingPathComponent("scratch-2"),
                workspaceCenter: NotificationCenter()
            )
            _ = try await coord.startAndRunSinglePhase(jobId: "job-meter-1", expectedRevision: 0, workOrderDigest: String(repeating: "b", count: 64))
            do {
                _ = try await coord.claimAndExecutePhase(jobId: "job-meter-1", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
                Issue.record("Expected meteredSpendNotConfirmed")
            } catch FencedAgentLaunchError.meteredSpendNotConfirmed(let providerId, let route) {
                #expect(providerId == "claude")
                #expect(route == "claude-metered")
            }
            #expect(await helper.claimCount == 0)
            #expect(await helper.recordCalls.isEmpty)

            let stopped = try await coord.stopBuild(jobId: "job-meter-1", expectedRevision: 1)
            #expect(stopped.status == .stopped)
            #expect(await coord.currentActiveJobId == nil)
        }

        // 3. Direct claimAndExecutePhase without calling start/nextStep uses helper.nextStep fallback.
        do {
            let helper = ApprovalPauseHelper(
                nextNetwork: "proxy", nextRequiresHost: true,
                nextChargeableRoute: "subscription", nextRequiresMetered: false,
                workDirPath: workDir.path
            )
            let spawner = RecordingSpawner()
            await spawner.configure(emitPgid: nil, waitForCancel: false)
            let approvals = ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals-3.json"))
            let metered = MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter())
            let spend = FactoryPhaseSpendRegistry()
            let launcher = FencedAgentLauncher(
                helper: StubFenceHelper(), spawner: spawner, hostApprovals: approvals, meteredSpend: metered,
                workspaceCenter: NotificationCenter(), home: "/Users/invented-home",
                factorySpendRegistry: spend, runtimeDirResolver: { _, _ in [] }
            )
            let coord = FactoryJobCoordinator(
                helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
                strictProxyTargets: [RoomAllowedProxyTarget(host: "127.0.0.1", port: 9)],
                stagingRoot: base.appendingPathComponent("staging-3").path,
                scratchParent: base.appendingPathComponent("scratch-3"),
                workspaceCenter: NotificationCenter()
            )
            do {
                _ = try await coord.claimAndExecutePhase(jobId: "job-direct-1", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
                Issue.record("Expected providerHostNotApproved via nextStep fallback")
            } catch FencedAgentLaunchError.providerHostNotApproved {}
            #expect(await helper.claimCount == 0)
            #expect(await helper.recordCalls.isEmpty)
            #expect(await coord.currentActiveJobId == "job-direct-1")

            try approvals.approve(providerId: "claude", host: "api.anthropic.com")
            _ = try await coord.claimAndExecutePhase(jobId: "job-direct-1", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
            #expect(await helper.claimCount == 1)
            #expect(await spawner.specs.count == 1)
        }

        // 4. Mid-race metered-spend revocation AFTER claimPhase -> Defense 2 preserves paused claim,
        //    never calls recordPhase(unknown), revokes spend while paused, blocks duplicate claimPhase,
        //    and resumes cleanly once confirmed.
        do {
            let metered = MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter())
            _ = metered.confirmExplicitly(providerId: "claude", chargeableRoute: "claude-metered")
            let helper = ApprovalPauseHelper(
                nextNetwork: "proxy", nextRequiresHost: true,
                nextChargeableRoute: "metered", nextRequiresMetered: true,
                workDirPath: workDir.path,
                onClaim: {
                    metered.revoke(providerId: "claude", chargeableRoute: "claude-metered")
                }
            )
            let spawner = RecordingSpawner()
            await spawner.configure(emitPgid: nil, waitForCancel: false)
            let approvals = ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals-4.json"))
            try approvals.approve(providerId: "claude", host: "api.anthropic.com")
            let spend = FactoryPhaseSpendRegistry()
            let launcher = FencedAgentLauncher(
                helper: StubFenceHelper(), spawner: spawner, hostApprovals: approvals, meteredSpend: metered,
                workspaceCenter: NotificationCenter(), home: "/Users/invented-home",
                factorySpendRegistry: spend, runtimeDirResolver: { _, _ in [] }
            )
            let coord = FactoryJobCoordinator(
                helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
                strictProxyTargets: [RoomAllowedProxyTarget(host: "127.0.0.1", port: 9)],
                stagingRoot: base.appendingPathComponent("staging-4").path,
                scratchParent: base.appendingPathComponent("scratch-4"),
                workspaceCenter: NotificationCenter()
            )
            _ = try await coord.startAndRunSinglePhase(jobId: "job-race-meter", expectedRevision: 0, workOrderDigest: String(repeating: "b", count: 64))
            do {
                _ = try await coord.claimAndExecutePhase(jobId: "job-race-meter", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
                Issue.record("Expected meteredSpendNotConfirmed after mid-race revocation")
            } catch FencedAgentLaunchError.meteredSpendNotConfirmed {}
            #expect(await helper.claimCount == 1)
            #expect(await helper.recordCalls.isEmpty)
            #expect(await coord.currentActiveJobId == "job-race-meter")
            #expect(await spawner.specs.count == 0)

            // Retry while still unconfirmed keeps paused claim without a second claimPhase call.
            do {
                _ = try await coord.claimAndExecutePhase(jobId: "job-race-meter", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
                Issue.record("Expected meteredSpendNotConfirmed while still unconfirmed")
            } catch FencedAgentLaunchError.meteredSpendNotConfirmed {}
            #expect(await helper.claimCount == 1)
            #expect(await helper.recordCalls.isEmpty)

            // Stale expectedRevision and mismatched planRevision MUST refuse with revision-conflict
            // while preserving the paused claim and active slot (Codex R10-F4; Claude R10-F4).
            for (badRev, badPlanRev) in [(0, 1), (1, 999)] {
                do {
                    _ = try await coord.claimAndExecutePhase(jobId: "job-race-meter", expectedRevision: badRev, phase: "build", attempt: 1, planRevision: badPlanRev)
                    Issue.record("Expected revision-conflict for (\(badRev), \(badPlanRev))")
                } catch let EngineHelperV5Error.refused(reason, _, details) {
                    #expect(reason == "revision-conflict")
                    #expect(details?.job?.status == .running)
                    #expect(details?.job?.jobRevision == 2)
                }
                #expect(await helper.claimCount == 1)
                #expect(await coord.currentActiveJobId == "job-race-meter")
            }

            // Confirm and resume: reuses paused claim (still claimCount == 1) and launches once.
            _ = metered.confirmExplicitly(providerId: "claude", chargeableRoute: "claude-metered")
            _ = try await coord.claimAndExecutePhase(jobId: "job-race-meter", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
            #expect(await helper.claimCount == 1)
            #expect(await spawner.specs.count == 1)
            #expect(await helper.recordCalls.isEmpty)
        }

        // 5. Mid-race provider-host refusal AFTER claimPhase -> Stop Build transitions cleanly to stopped.
        do {
            let helper = ApprovalPauseHelper(
                nextNetwork: "none", nextRequiresHost: false,
                nextChargeableRoute: "none", nextRequiresMetered: false,
                claimNetwork: "proxy", claimRequiresHost: true,
                claimChargeableRoute: "subscription", claimRequiresMetered: false,
                workDirPath: workDir.path
            )
            let spawner = RecordingSpawner()
            let approvals = ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals-5.json"))
            let metered = MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter())
            let spend = FactoryPhaseSpendRegistry()
            let launcher = FencedAgentLauncher(
                helper: StubFenceHelper(), spawner: spawner, hostApprovals: approvals, meteredSpend: metered,
                workspaceCenter: NotificationCenter(), home: "/Users/invented-home",
                factorySpendRegistry: spend, runtimeDirResolver: { _, _ in [] }
            )
            let coord = FactoryJobCoordinator(
                helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
                strictProxyTargets: [RoomAllowedProxyTarget(host: "127.0.0.1", port: 9)],
                stagingRoot: base.appendingPathComponent("staging-5").path,
                scratchParent: base.appendingPathComponent("scratch-5"),
                workspaceCenter: NotificationCenter()
            )
            _ = try await coord.startAndRunSinglePhase(jobId: "job-race-host", expectedRevision: 0, workOrderDigest: String(repeating: "b", count: 64))
            do {
                _ = try await coord.claimAndExecutePhase(jobId: "job-race-host", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
                Issue.record("Expected providerHostNotApproved after claim")
            } catch FencedAgentLaunchError.providerHostNotApproved {}
            #expect(await helper.claimCount == 1)
            #expect(await helper.recordCalls.isEmpty)
            #expect(await coord.currentActiveJobId == "job-race-host")

            // Stop from stale rev 1 retries with claimed rev 2 and settles as stopped.
            let stopped = try await coord.stopBuild(jobId: "job-race-host", expectedRevision: 1)
            #expect(stopped.status == .stopped)
            #expect(stopped.jobRevision == 3)
            #expect(await coord.currentActiveJobId == nil)
        }

        // 6. Fallback helper.nextStep returning .ended releases slot and throws jobAlreadyEnded (Claude R10-F5).
        do {
            let helper = ApprovalPauseHelper(
                nextNetwork: "proxy", nextRequiresHost: true,
                nextChargeableRoute: "subscription", nextRequiresMetered: false,
                workDirPath: workDir.path,
                nextEndedTransition: (status: .failed, revision: 3)
            )
            let spawner = RecordingSpawner()
            let approvals = ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals-6.json"))
            let metered = MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter())
            let spend = FactoryPhaseSpendRegistry()
            let launcher = FencedAgentLauncher(
                helper: StubFenceHelper(), spawner: spawner, hostApprovals: approvals, meteredSpend: metered,
                workspaceCenter: NotificationCenter(), home: "/Users/invented-home",
                factorySpendRegistry: spend, runtimeDirResolver: { _, _ in [] }
            )
            let coord = FactoryJobCoordinator(
                helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
                strictProxyTargets: [RoomAllowedProxyTarget(host: "127.0.0.1", port: 9)],
                stagingRoot: base.appendingPathComponent("staging-6").path,
                scratchParent: base.appendingPathComponent("scratch-6"),
                workspaceCenter: NotificationCenter()
            )
            do {
                _ = try await coord.claimAndExecutePhase(jobId: "job-ended-next", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
                Issue.record("Expected jobAlreadyEnded from nextStep fallback")
            } catch let err as FactoryCoordinatorError {
                #expect(err == .jobAlreadyEnded(status: .failed, jobRevision: 3))
            }
            #expect(await helper.claimCount == 0)
            #expect(await coord.currentActiveJobId == nil)
        }

        // 7. Sleep/teardown while paused after claim settles unknown with nil failureCode and blocks retry (Claude R10-F6).
        do {
            let helper = ApprovalPauseHelper(
                nextNetwork: "none", nextRequiresHost: false,
                nextChargeableRoute: "none", nextRequiresMetered: false,
                claimNetwork: "proxy", claimRequiresHost: true,
                claimChargeableRoute: "subscription", claimRequiresMetered: false,
                workDirPath: workDir.path
            )
            let spawner = RecordingSpawner()
            let approvals = ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals-7.json"))
            let metered = MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter())
            let spend = FactoryPhaseSpendRegistry()
            let launcher = FencedAgentLauncher(
                helper: StubFenceHelper(), spawner: spawner, hostApprovals: approvals, meteredSpend: metered,
                workspaceCenter: NotificationCenter(), home: "/Users/invented-home",
                factorySpendRegistry: spend, runtimeDirResolver: { _, _ in [] }
            )
            let coord = FactoryJobCoordinator(
                helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
                strictProxyTargets: [RoomAllowedProxyTarget(host: "127.0.0.1", port: 9)],
                stagingRoot: base.appendingPathComponent("staging-7").path,
                scratchParent: base.appendingPathComponent("scratch-7"),
                workspaceCenter: NotificationCenter()
            )
            _ = try await coord.startAndRunSinglePhase(jobId: "job-sleep-paused", expectedRevision: 0, workOrderDigest: String(repeating: "b", count: 64))
            do {
                _ = try await coord.claimAndExecutePhase(jobId: "job-sleep-paused", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
                Issue.record("Expected providerHostNotApproved after claim")
            } catch FencedAgentLaunchError.providerHostNotApproved {}
            #expect(await helper.claimCount == 1)
            #expect(await helper.recordCalls.isEmpty)

            await coord.tearDownActiveBuild(reason: "sleep")
            #expect(await coord.currentActiveJobId == nil)
            let records = await helper.recordCalls
            #expect(records.count == 1)
            #expect(records.first?.status == .unknown)
            #expect(records.first?.failure == nil)

            try approvals.approve(providerId: "claude", host: "api.anthropic.com")
            do {
                _ = try await coord.claimAndExecutePhase(jobId: "job-sleep-paused", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
                Issue.record("Expected cancelledBeforeLaunch after sleep teardown")
            } catch let err as FactoryCoordinatorError {
                #expect(err == .cancelledBeforeLaunch)
            }
            #expect(await helper.claimCount == 1)
        }

        // 8. app-quit teardown while paused after claim returns immediately without calling recordPhase (Claude R11-F5).
        do {
            let helper = ApprovalPauseHelper(
                nextNetwork: "none", nextRequiresHost: false,
                nextChargeableRoute: "none", nextRequiresMetered: false,
                claimNetwork: "proxy", claimRequiresHost: true,
                claimChargeableRoute: "subscription", claimRequiresMetered: false,
                workDirPath: workDir.path
            )
            let spawner = RecordingSpawner()
            let approvals = ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals-8.json"))
            let metered = MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter())
            let spend = FactoryPhaseSpendRegistry()
            let launcher = FencedAgentLauncher(
                helper: StubFenceHelper(), spawner: spawner, hostApprovals: approvals, meteredSpend: metered,
                workspaceCenter: NotificationCenter(), home: "/Users/invented-home",
                factorySpendRegistry: spend, runtimeDirResolver: { _, _ in [] }
            )
            let coord = FactoryJobCoordinator(
                helper: helper, spendRegistry: spend, fencedLauncherProvider: { launcher }, cliPolicy: cli,
                strictProxyTargets: [RoomAllowedProxyTarget(host: "127.0.0.1", port: 9)],
                stagingRoot: base.appendingPathComponent("staging-8").path,
                scratchParent: base.appendingPathComponent("scratch-8"),
                workspaceCenter: NotificationCenter()
            )
            _ = try await coord.startAndRunSinglePhase(jobId: "job-quit-paused", expectedRevision: 0, workOrderDigest: String(repeating: "b", count: 64))
            do {
                _ = try await coord.claimAndExecutePhase(jobId: "job-quit-paused", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
                Issue.record("Expected providerHostNotApproved after claim")
            } catch FencedAgentLaunchError.providerHostNotApproved {}
            #expect(await helper.claimCount == 1)

            await coord.tearDownActiveBuild(reason: "app-quit")
            #expect(await coord.currentActiveJobId == nil)
            #expect(await helper.recordCalls.isEmpty)

            try approvals.approve(providerId: "claude", host: "api.anthropic.com")
            do {
                _ = try await coord.claimAndExecutePhase(jobId: "job-quit-paused", expectedRevision: 1, phase: "build", attempt: 1, planRevision: 1)
                Issue.record("Expected cancelledBeforeLaunch after app-quit teardown")
            } catch let err as FactoryCoordinatorError {
                #expect(err == .cancelledBeforeLaunch)
            }
            #expect(await helper.claimCount == 1)
        }
    }
}
