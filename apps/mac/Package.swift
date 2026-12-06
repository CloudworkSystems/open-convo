// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "VoiceCursorMac",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "VoiceCursorMac", targets: ["VoiceCursorMac"]),
        .executable(name: "VoiceCursorPolicyCheck", targets: ["VoiceCursorPolicyCheck"]),
        // Bundled next to the app's executable; one per participant run.
        .executable(name: "ParticipantSupervisor", targets: ["ParticipantSupervisor"]),
        // Packaging tool: writes and verifies the Desk bundle manifest.
        .executable(name: "DeskBundleManifest", targets: ["DeskBundleManifest"])
    ],
    dependencies: [
        // The app's updater (docs/plans/app-self-update.md), pinned to one
        // exact version. Only AppUpdateSparkle links it.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")
    ],
    targets: [
        // Which copy is running (the real app or "True Convo Test") and every
        // name that follows from it. Pure Foundation; read by the app, the
        // Desk window kit and the participant log.
        .target(name: "TrueConvoIdentity"),
        .testTarget(
            name: "TrueConvoIdentityTests",
            // VoiceCursorCore only so a test can run the real launch sweep
            // (TemporaryAudioStore) against an invented, linked archive.
            dependencies: ["TrueConvoIdentity", "VoiceCursorCore"]
        ),
        .target(name: "VoiceCursorCore"),
        .testTarget(
            name: "VoiceCursorCoreTests",
            dependencies: ["VoiceCursorCore"]
        ),
        // Remembered corrections ("remember this fix"), brought in from Beta Zero.
        .target(name: "CorrectionMemory"),
        .testTarget(
            name: "CorrectionMemoryTests",
            dependencies: ["CorrectionMemory"]
        ),
        // Dictation words sealed on disk (step 2, PR 4): the archive's own
        // key under the Desk store's custody rules, sealed files and history
        // lines, and the sealed word-fix file.
        .target(
            name: "ArchiveProtection",
            dependencies: ["DeskHost", "CorrectionMemory"]
        ),
        .testTarget(
            name: "ArchiveProtectionTests",
            dependencies: ["ArchiveProtection", "DeskHost", "CorrectionMemory"]
        ),
        // Step 2, PR 5: the kill-and-reopen proof. A test-only writer that is
        // SIGKILLed at random moments (never bundled), and the tests that
        // reopen what it left and check nothing acknowledged was lost and
        // nothing is damaged or readable.
        .executableTarget(
            name: "ProtectionProofHost",
            dependencies: ["ArchiveProtection", "DeskHost"],
            path: "Sources/ParticipantTestFakes/ProtectionProofHost"
        ),
        .testTarget(
            name: "ProtectionProofTests",
            dependencies: ["ArchiveProtection", "DeskHost"]
        ),
        // Native side of the Desk join proof (docs/desk-native-join-contract.md).
        // Pure Swift: no AppKit or WebKit, so every refusal is unit-testable.
        .target(name: "DeskHost"),
        .testTarget(
            name: "DeskHostTests",
            dependencies: ["DeskHost"],
            // Shared invented vectors from the Desk side (apps/desk/tests/fixtures).
            resources: [.copy("Fixtures/native-host-v1.json")]
        ),
        // WebKit glue for DeskHost: the trueConvoHost reply handler, the
        // trueConvoHostBootstrap user script, the trueconvo-host DOM event
        // sink, the trueconvo-desk scheme handler and the web view factory.
        .target(
            name: "DeskHostWebKit",
            dependencies: ["DeskHost"]
        ),
        .testTarget(
            name: "DeskHostWebKitTests",
            dependencies: ["DeskHostWebKit", "DeskHost"],
            // Same shared vectors as DeskHostTests (apps/desk/tests/fixtures).
            resources: [.copy("Fixtures/native-host-v1.json")]
        ),
        // One subscription participant's process (docs/desk-native-participant-contract.md
        // section 11). Nothing here resolves or runs the real CLI: its path is
        // always injected, and availability answers `overflow-unverified`.
        // The supervisor's state machine and control codec, Darwin only.
        .target(
            name: "ParticipantSupervisorCore",
            path: "Sources/ParticipantSupervisor/Core"
        ),
        .executableTarget(
            name: "ParticipantSupervisor",
            dependencies: ["ParticipantSupervisorCore"],
            path: "Sources/ParticipantSupervisor/Main"
        ),
        // App side: spawner, control client, stream reader, run driver.
        .target(
            name: "ParticipantProcess",
            dependencies: ["DeskHost", "ParticipantSupervisorCore", "TrueConvoIdentity"]
        ),
        // The participant lane behind HostRouter (contract sections 3-10):
        // one launch-scoped coordinator actor. Linking it constructs nothing
        // (Codex Q1, Q19); only ParticipantAppWiring constructs it, and only
        // for True Convo Test (step 3 PR 4b).
        .target(
            name: "ParticipantCoordinator",
            dependencies: ["DeskHost", "ParticipantProcess"]
        ),
        // The local-model route (contract section 20): Ollama on this Mac only.
        // DeskHost for the catalog seam a participant host reads
        // (`LocalCatalogReading`). Besides tests, only ParticipantAppWiring
        // links it (step 3 PR 4b).
        .target(
            name: "LocalModelRoute",
            dependencies: ["DeskHost", "ParticipantProcess"]
        ),
        // Step 3 PR 4b: the app's one participant lane, the local route in
        // True Convo Test only (nil for the real app). The Claude Code
        // adapter's PR 4b adds the Claude entry there, in True Convo Test
        // only: section 17's owner and its window controls, section 21.4's
        // approval and its control (DeskWindowKit for the Desk session's
        // store), and the production launcher.
        .target(
            name: "ParticipantAppWiring",
            dependencies: ["DeskHost", "DeskWindowKit", "LocalModelRoute", "ParticipantCoordinator", "ParticipantDeskControls",
                           "ParticipantProcess", "TrueConvoIdentity"]
        ),
        .testTarget(
            name: "LocalModelRouteTests",
            dependencies: ["LocalModelRoute", "ParticipantProcess", "DeskHost"]
        ),
        // Test-only helpers, never bundled: a fake CLI, a host that plays the
        // app (so a test can SIGKILL it), a supervisor test build that can
        // pause before it watches the app and records how it saw the app go,
        // and an availability probe.
        .executableTarget(
            name: "ParticipantFakeCLI",
            path: "Sources/ParticipantTestFakes/FakeCLI"
        ),
        .executableTarget(
            name: "ParticipantTestHost",
            dependencies: ["ParticipantProcess"],
            path: "Sources/ParticipantTestFakes/TestHost"
        ),
        .executableTarget(
            name: "ParticipantPausingSupervisor",
            dependencies: ["ParticipantSupervisorCore"],
            path: "Sources/ParticipantTestFakes/PausingSupervisor"
        ),
        // Step 3, PR 5: the kill-mid-reply proof's app (the app's own lane,
        // through the Desk's lane seam, its host and store, with the test's
        // fake Ollama), which a test SIGKILLs mid-reply. Debug builds only
        // (it reaches internals through @testable), never bundled, and kept
        // under Tests/ so the Sources gates (no @testable, no HostRouter)
        // still cover all product code.
        .executableTarget(
            name: "LocalConversationProofHost",
            dependencies: ["DeskHost", "LocalModelRoute", "ParticipantAppWiring"],
            path: "Tests/LocalConversationProofHost"
        ),
        // The Claude Code adapter's PR 4-proof: the fake-CLI kill proof's app
        // (the app's Claude pin, the real coordinator over section 17's
        // owner, its host and store, the production launcher and supervisor,
        // with the test's fake CLI), which a test SIGKILLs mid-reply. Debug
        // builds only, never bundled, and kept under Tests/ like the local
        // proof's app, so the Sources gates still cover all product code.
        .executableTarget(
            name: "ClaudeConversationProofHost",
            // DeskHostWebKit, DeskWindowKit and TrueConvoIdentity for the real
            // quit path's mode (PR 5): the app's Desk session, its page host
            // and True Convo Test's identity, under the real NSApp.terminate.
            dependencies: ["DeskHost", "DeskHostWebKit", "DeskWindowKit", "ParticipantAppWiring", "ParticipantCoordinator",
                           "ParticipantProcess", "TrueConvoIdentity"],
            path: "Tests/ClaudeConversationProofHost"
        ),
        // Prints the shipping availability answer, run by a test with invented
        // environment, arguments, defaults and files.
        .executableTarget(
            name: "ParticipantAvailabilityProbe",
            dependencies: ["DeskHost", "ParticipantProcess"],
            path: "Sources/ParticipantTestFakes/AvailabilityProbe"
        ),
        // Section 17's owner, and section 21.4's approval in the open Desk's
        // store (DeskHost), as the Desk window's native controls see them
        // (plan F4; the Claude Code adapter's PR 4a). Besides the test
        // target, only the app's lane wiring links it (the adapter's PR 4b),
        // which gives the window the controls in True Convo Test only.
        .target(
            name: "ParticipantDeskControls",
            dependencies: ["DeskHost", "DeskWindowKit", "ParticipantProcess"]
        ),
        // The engine helper's client (docs/plans/engine-join-runs.md): contract
        // v1's types, and one helper process started under the participant
        // supervisor, asked one request at a time, stopped. Not linked by the
        // app until the plan's pull request 6.
        .target(
            name: "EngineHelperClient",
            dependencies: ["ParticipantProcess", "ParticipantSupervisorCore"]
        ),
        // The engine helper behind the Desk window's status line (the plan's
        // pull request 4). Not linked by the app until pull request 6.
        .target(
            name: "EngineHelperDeskControls",
            dependencies: ["DeskWindowKit", "EngineHelperClient"]
        ),
        .testTarget(
            name: "EngineHelperDeskControlsTests",
            dependencies: ["EngineHelperDeskControls", "EngineHelperClient", "DeskWindowKit"]
        ),
        // The plan's pull request 6: the engine join as the app wires it, in
        // True Convo Test only (nil for the real app).
        .target(
            name: "EngineHelperAppWiring",
            dependencies: ["DeskWindowKit", "EngineHelperClient", "EngineHelperDeskControls", "TrueConvoIdentity"]
        ),
        .testTarget(
            name: "EngineHelperAppWiringTests",
            dependencies: ["EngineHelperAppWiring", "EngineHelperClient", "EngineHelperDeskControls", "DeskWindowKit",
                           "TrueConvoIdentity"]
        ),
        // Test-only, never bundled: plays the app so the kill proof can SIGKILL it.
        .executableTarget(
            name: "EngineHelperTestHost",
            dependencies: ["EngineHelperClient"]
        ),
        .testTarget(
            name: "EngineHelperClientTests",
            dependencies: ["EngineHelperClient", "ParticipantProcess", "ParticipantSupervisorCore"],
            // A byte copy of docs/engine-helper-v1.json; a test fails if it differs.
            resources: [.copy("Fixtures/engine-helper-v1.json")]
        ),
        .testTarget(
            name: "ParticipantProcessTests",
            // DeskHostWebKit and DeskWindowKit only so tests can drive the real
            // coordinator through the WebKit glue and the Desk session (plan
            // S11's end-to-end proof); those targets still never depend on the
            // coordinator, and the app reaches it only through
            // ParticipantAppWiring.
            // LocalModelRoute only so the shared local vectors run through
            // the real catalog parser (step 3 PR 3b); ParticipantAppWiring to
            // check the app's lane and run the opt-in end-to-end check (4b).
            dependencies: ["ParticipantProcess", "ParticipantSupervisorCore", "DeskHost", "ParticipantCoordinator",
                           "DeskHostWebKit", "DeskWindowKit", "ParticipantDeskControls", "LocalModelRoute",
                           "ParticipantAppWiring"],
            // Byte copies of the shared participant vectors (apps/desk/tests/fixtures);
            // ParticipantVectorTests, LocalVectorTests and ClaudeVectorTests fail
            // if a copy ever differs. cli-2.1.319:
            // invented streams in the shapes PREDICTED for Claude Code 2.1.319
            // (F1; its README), which StreamConformanceTests replays.
            resources: [.copy("Fixtures/native-participant-v1.json"), .copy("Fixtures/native-participant-local-v1.json"),
                        .copy("Fixtures/native-participant-claude-v1.json"), .copy("Fixtures/cli-2.1.319")]
        ),
        // The Desk window for the Mac app (invented data only): its folders,
        // the bundled Desk's location, one Desk session per app run, lock
        // signals, owner verification, the window and quitting.
        .target(
            name: "DeskWindowKit",
            dependencies: ["DeskHost", "DeskHostWebKit", "TrueConvoIdentity"]
        ),
        .testTarget(
            name: "DeskWindowKitTests",
            dependencies: ["DeskWindowKit", "DeskHost", "DeskHostWebKit", "TrueConvoIdentity"]
        ),
        // Reads the calendars on this Mac through Apple's calendar framework,
        // read only (docs/plans/calendar-through-the-mac.md, PR 1).
        .target(name: "CalendarReader"),
        .testTarget(
            name: "CalendarReaderTests",
            dependencies: ["CalendarReader"]
        ),
        // The app's updater, without Sparkle: which feed address is allowed,
        // where the app runs from, the first-run question, and which update
        // failures are shown and in what words (docs/plans/app-self-update.md).
        .target(name: "AppUpdate"),
        .testTarget(
            name: "AppUpdateTests",
            dependencies: ["AppUpdate"]
        ),
        // Sparkle 2 behind AppUpdate: the updater, its dialogs and the offer
        // to move the app to Applications. The test copy never starts it.
        .target(
            name: "AppUpdateSparkle",
            dependencies: ["AppUpdate", "TrueConvoIdentity", .product(name: "Sparkle", package: "Sparkle")]
        ),
        .executableTarget(
            name: "DeskBundleManifest",
            dependencies: ["DeskHost", "DeskHostWebKit"]
        ),
        .executableTarget(
            name: "VoiceCursorMac",
            dependencies: ["VoiceCursorCore", "CorrectionMemory", "ArchiveProtection", "DeskHost", "DeskHostWebKit", "DeskWindowKit", "TrueConvoIdentity",
                           "ParticipantAppWiring", "CalendarReader", "EngineHelperAppWiring", "AppUpdateSparkle"]
        ),
        .executableTarget(
            name: "VoiceCursorPolicyCheck",
            dependencies: ["VoiceCursorCore"]
        )
    ]
)
