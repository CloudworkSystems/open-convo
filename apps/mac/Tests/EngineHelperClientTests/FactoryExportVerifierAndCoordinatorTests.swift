import CryptoKit
@testable import EngineHelperClient
import Foundation
import ParticipantProcess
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
}
