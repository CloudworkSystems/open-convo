import AppUpdate
import XCTest

/// Invented feed addresses and keys only (example.com, invented key text).
final class UpdatePolicyTests: XCTestCase {
    private let good: [String: Any] = [
        "SUFeedURL": "https://updates.example.com/appcast.xml",
        "SUPublicEDKey": "invented-public-key",
        "SUAllowsAutomaticUpdates": false,
        "SUAutomaticallyUpdate": false,
        "SUEnableSystemProfiling": false,
    ]

    private func state(_ info: [String: Any], test: Bool = false, app: Bool = true) -> UpdatePolicy.State {
        UpdatePolicy.state(info: info, isTestCopy: test, isAppBundle: app)
    }

    func testOnWithEverythingRight() {
        XCTAssertEqual(state(good), .on(feed: URL(string: "https://updates.example.com/appcast.xml")!))
    }

    func testTestCopyIsAlwaysOff() {
        XCTAssertEqual(state(good, test: true), .off(.testCopy))
    }

    func testNotAnAppBundleIsOff() {
        XCTAssertEqual(state(good, app: false), .off(.notAnAppBundle))
    }

    func testNoFeedIsOff() {
        var info = good
        info["SUFeedURL"] = nil
        XCTAssertEqual(state(info), .off(.noFeed))
        info["SUFeedURL"] = ""
        XCTAssertEqual(state(info), .off(.noFeed))
    }

    func testOnlyHTTPSFeedsAreAllowed() {
        for feed in ["http://updates.example.com/appcast.xml", "ftp://updates.example.com/a", "file:///tmp/appcast.xml",
                     "https:///appcast.xml", "https://user:pw@updates.example.com/appcast.xml", "updates.example.com/appcast.xml"] {
            var info = good
            info["SUFeedURL"] = feed
            XCTAssertEqual(state(info), .off(.insecureFeed), feed)
        }
        var info = good
        info["SUFeedURL"] = "HTTPS://updates.example.com/appcast.xml"
        XCTAssertNotEqual(state(info), .off(.insecureFeed))
    }

    func testNoPublicKeyIsOff() {
        var info = good
        info["SUPublicEDKey"] = nil
        XCTAssertEqual(state(info), .off(.noPublicKey))
        info["SUPublicEDKey"] = "  "
        XCTAssertEqual(state(info), .off(.noPublicKey))
    }

    func testAutomaticInstallMustBeOffAndPresent() {
        for key in ["SUAllowsAutomaticUpdates", "SUAutomaticallyUpdate"] {
            var info = good
            info[key] = true
            XCTAssertEqual(state(info), .off(.automaticInstallAllowed), key)
            info[key] = nil
            XCTAssertEqual(state(info), .off(.automaticInstallAllowed), key)
            info[key] = "NO"
            XCTAssertEqual(state(info), .off(.automaticInstallAllowed), key)
        }
    }

    func testSystemProfileMustBeOff() {
        var info = good
        info["SUEnableSystemProfiling"] = true
        XCTAssertEqual(state(info), .off(.systemProfileOn))
        info["SUEnableSystemProfiling"] = nil
        XCTAssertEqual(state(info), .on(feed: URL(string: "https://updates.example.com/appcast.xml")!))
    }

    /// The packaged app's own Info.plist has the fixed keys right, and no
    /// feed address (that is added only when a release is packaged).
    func testPackagingInfoPlistKeys() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Packaging/Info.plist")
        let info = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: Any])
        XCTAssertEqual(info["SUAllowsAutomaticUpdates"] as? Bool, false)
        XCTAssertEqual(info["SUAutomaticallyUpdate"] as? Bool, false)
        XCTAssertEqual(info["SUEnableSystemProfiling"] as? Bool, false)
        XCTAssertNil(info["SUFeedURL"])
        XCTAssertNil(info["SUPublicEDKey"])
        XCTAssertNil(info["SUEnableAutomaticChecks"], "the first-run question decides automatic checks")
    }
}

final class AppLocationTests: XCTestCase {
    private let home = "/Users/invented"

    func testApplicationsFolders() {
        XCTAssertEqual(AppLocation.classify(bundlePath: "/Applications/True Convo.app", home: home), .applications)
        XCTAssertEqual(AppLocation.classify(bundlePath: "/Applications/Tools/True Convo.app", home: home), .applications)
        XCTAssertEqual(AppLocation.classify(bundlePath: "/Users/invented/Applications/True Convo.app", home: home), .applications)
    }

    func testTranslocatedDiskImageAndElsewhere() {
        XCTAssertEqual(AppLocation.classify(
            bundlePath: "/private/var/folders/ab/cd/T/AppTranslocation/0000-INVENTED/d/True Convo.app", home: home), .translocated)
        XCTAssertEqual(AppLocation.classify(bundlePath: "/Volumes/True Convo/True Convo.app", home: home), .diskImage)
        XCTAssertEqual(AppLocation.classify(bundlePath: "/Users/invented/Downloads/True Convo.app", home: home), .elsewhere)
        XCTAssertEqual(AppLocation.classify(bundlePath: "/ApplicationsOld/True Convo.app", home: home), .elsewhere)
        XCTAssertEqual(AppLocation.classify(bundlePath: "/Applications/../tmp/True Convo.app", home: home), .elsewhere)
        XCTAssertEqual(AppLocation.classify(bundlePath: "/Users/other/Applications/True Convo.app", home: home), .elsewhere)
    }

    func testDestinationIsTheMacsApplicationsFolder() {
        let destination = AppLocation.destination(bundleName: "True Convo.app", home: home, canWriteToSystemFolder: true)
        XCTAssertEqual(destination.path, "/Applications/True Convo.app")
        XCTAssertEqual(AppLocation.classify(bundlePath: destination.path, home: home), .applications)
    }

    func testStandardAccountMovesToItsOwnApplicationsFolder() {
        let destination = AppLocation.destination(bundleName: "True Convo.app", home: home, canWriteToSystemFolder: false)
        XCTAssertEqual(destination.path, "/Users/invented/Applications/True Convo.app")
        XCTAssertEqual(AppLocation.classify(bundlePath: destination.path, home: home), .applications,
                       "the updater must start from where the offer puts the app")
    }
}

final class AppReplacementTests: XCTestCase {
    private var root: URL!
    private var source: URL { root.appendingPathComponent("Downloads/Invented.app") }
    private var destination: URL { root.appendingPathComponent("Applications/Invented.app") }
    private var trashed: URL { root.appendingPathComponent("Trash/Invented.app") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("app-replacement-\(UUID().uuidString)")
        try write("new", into: source)
        try FileManager.default.createDirectory(at: trashed.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func write(_ text: String, into app: URL) throws {
        if !FileManager.default.fileExists(atPath: app.path) { _ = try identify(app, build: "1") }
        try Data(text.utf8).write(to: app.appendingPathComponent("version"))
    }

    private func version(_ app: URL) -> String? {
        try? String(contentsOf: app.appendingPathComponent("version"), encoding: .utf8)
    }

    private func inApplications() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path)
    }

    private func trash(_ item: URL) throws -> URL? {
        try FileManager.default.moveItem(at: item, to: trashed)
        return trashed
    }

    func testMakesTheFolderWhenItIsMissing() throws {
        try AppReplacement.place(copyOf: source, at: destination, trash: trash)
        XCTAssertEqual(version(destination), "new")
        XCTAssertEqual(try inApplications(), ["Invented.app"])
    }

    func testReplacesAnOlderCopyAndTrashesIt() throws {
        try write("old", into: destination)
        try AppReplacement.place(copyOf: source, at: destination, trash: trash)
        XCTAssertEqual(version(destination), "new")
        XCTAssertEqual(version(trashed), "old")
        XCTAssertEqual(try inApplications(), ["Invented.app"])
    }

    func testFailedCopyLeavesTheInstalledAppAlone() throws {
        try write("old", into: destination)
        try FileManager.default.removeItem(at: source)
        XCTAssertThrowsError(try AppReplacement.place(copyOf: source, at: destination, trash: trash))
        XCTAssertEqual(version(destination), "old")
        XCTAssertNil(version(trashed), "nothing is trashed before the copy is finished")
        XCTAssertEqual(try inApplications(), ["Invented.app"])
    }

    private func app(_ name: String, build: String, id: String = "invented.app") throws -> URL {
        try identify(root.appendingPathComponent(name), build: build, id: id)
    }

    private func identify(_ app: URL, build: String, id: String = "invented.app") throws -> URL {
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleVersion": build], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }

    func testADifferentAppWithTheSameNameIsNeverReplaced() throws {
        let download = try app("Downloads/Invented.app", build: "9")
        try write("theirs", into: try app("Applications/Invented.app", build: "1", id: "invented.other"))
        XCTAssertThrowsError(try AppReplacement.place(copyOf: download, at: destination, trash: trash)) {
            XCTAssertTrue($0 is AppReplacement.DifferentAppThere)
        }
        XCTAssertEqual(version(destination), "theirs")
        XCTAssertEqual(try inApplications(), ["Invented.app"])
        // One that doesn't say who it is isn't replaced either, whatever the source says.
        for unreadable in [[destination], [destination, download]] {
            for app in unreadable { try Data().write(to: app.appendingPathComponent("Contents/Info.plist")) }
            XCTAssertThrowsError(try AppReplacement.place(copyOf: download, at: destination, trash: trash))
            XCTAssertEqual(version(destination), "theirs")
        }
        // The same app, older, is replaced.
        _ = try app("Downloads/Invented.app", build: "9")
        _ = try app("Applications/Invented.app", build: "8")
        try AppReplacement.place(copyOf: download, at: destination, trash: trash)
        XCTAssertEqual(version(destination), "new")
        XCTAssertEqual(version(trashed), "theirs")
    }

    func testAnOlderDownloadFindsTheNewerInstalledCopy() throws {
        let download = try app("Download.app", build: "9")
        let older = try app("Older.app", build: "8"), same = try app("Same.app", build: "9")
        let newer = try app("Newer.app", build: "10"), newest = try app("Newest.app", build: "11")
        let other = try app("Other.app", build: "99", id: "invented.other")
        let missing = root.appendingPathComponent("Missing.app")
        XCTAssertNil(AppReplacement.newerInstalled(than: download, among: [older, same, other, missing]))
        XCTAssertEqual(AppReplacement.newerInstalled(than: download, among: [missing, newer]), newer, "10 is newer than 9")
        XCTAssertEqual(AppReplacement.newerInstalled(than: download, among: [newest, newer]), newest)
        XCTAssertEqual(AppLocation.installedPlaces(bundleName: "Invented.app", home: "/Users/invented").map(\.path),
                       ["/Applications/Invented.app", "/Users/invented/Applications/Invented.app"])
    }

    func testFailedLastStepPutsTheInstalledAppBack() throws {
        try write("old", into: destination)
        XCTAssertThrowsError(try AppReplacement.place(copyOf: source, at: destination, trash: { item in
            let place = try self.trash(item)
            // Take the finished copy away, so the last step fails.
            for name in try self.inApplications() {
                try FileManager.default.removeItem(at: item.deletingLastPathComponent().appendingPathComponent(name))
            }
            return place
        }))
        XCTAssertEqual(version(destination), "old")
        XCTAssertEqual(try inApplications(), ["Invented.app"])
    }
}

final class QuietMomentTests: XCTestCase {
    @MainActor
    private func spin(_ seconds: TimeInterval = 0.2) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

    /// For what must happen: waits for it, so a slow machine only takes longer.
    @MainActor
    private func spin(until done: () -> Bool) {
        let limit = Date(timeIntervalSinceNow: 20)
        while !done(), Date() < limit { spin(0.02) }
    }

    /// The trap this avoids: a loop nested in a main-queue job runs no other
    /// main-queue work. One nested in this block does.
    @MainActor
    func testMainQueueWorkKeepsRunningWhileADialogWaits() {
        let moment = QuietMoment { false }
        var ranInside = false
        var sawIt = false
        var finished = false
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                moment.run {
                    DispatchQueue.main.async { ranInside = true }
                    self.spin { ranInside }
                    sawIt = ranInside
                    finished = true
                }
            }
        }
        spin { finished }
        XCTAssertTrue(sawIt)
    }

    @MainActor
    func testWaitsWhileBusyThenRunsInOrder() {
        var busy = true
        var ran: [Int] = []
        let moment = QuietMoment(retryEvery: 0.02) { busy }
        moment.run { ran.append(1) }
        moment.run { ran.append(2) }
        spin()
        XCTAssertEqual(ran, [])
        busy = false
        spin { ran.count == 2 }
        XCTAssertEqual(ran, [1, 2])
    }

    @MainActor
    func testDroppedWorkNeverRuns() {
        var busy = true
        var ran: [Int] = []
        let moment = QuietMoment(retryEvery: 0.02) { busy }
        moment.run { ran.append(1) }
        spin(0.05)
        moment.dropWaiting()
        busy = false
        spin()
        XCTAssertEqual(ran, [])
        moment.run { ran.append(2) }
        spin { !ran.isEmpty }
        XCTAssertEqual(ran, [2])
    }

    /// Codex on 59824c6: the close question knows only finished words, so a
    /// recording is waited for, before it and when one began while it was open.
    @MainActor
    func testTheAppNeverClosesDuringARecording() {
        var busy = true
        var asked = 0
        var answers: [Bool] = []
        let moment = QuietMoment(retryEvery: 0.02) { busy }
        moment.askToClose({ answer in
            asked += 1
            if asked == 1 { busy = true }
            answer(true)
        }, answer: { answers.append($0) })
        spin()
        XCTAssertEqual(asked, 0)
        busy = false
        spin { asked == 1 }
        spin()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(answers, [])
        busy = false
        spin { !answers.isEmpty }
        XCTAssertEqual(asked, 2)
        XCTAssertEqual(answers, [true])
    }

    /// Codex on 41bad0d: an update that ended asks nothing more, even when a
    /// recording began while its close question was open.
    @MainActor
    func testAnEndedUpdateNeverAsksToCloseAgain() {
        var busy = false
        var asked = 0
        var answers: [Bool] = []
        let moment = QuietMoment(retryEvery: 0.02) { busy }
        moment.askToClose({ answer in
            asked += 1
            moment.dropWaiting()
            busy = true
            answer(true)
        }, answer: { answers.append($0) })
        spin { asked == 1 }
        busy = false
        spin()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(answers, [])
    }

    /// Words land just after dictation ends.
    @MainActor
    func testWaitsOneMoreLookAfterDictationEnds() {
        var looks = 0
        var ranAt = 0
        let moment = QuietMoment(retryEvery: 0.02) { looks += 1; return looks == 1 }
        moment.run { ranAt = looks }
        spin { ranAt > 0 }
        XCTAssertEqual(ranAt, 3)
    }

    /// An update that ended while its question was open gets no answer.
    @MainActor
    func testAnAnswerAfterTheUpdateEndedIsDropped() {
        let moment = QuietMoment { false }
        var answers: [String] = []
        let old = moment.untilDropped { answers.append($0) }
        old("before")
        moment.dropWaiting()
        old("late")
        moment.untilDropped { answers.append($0) }("next")
        XCTAssertEqual(answers, ["before", "next"])
    }
}

final class UpdateQuestionTests: XCTestCase {
    func testAskedOnlyOnce() {
        XCTAssertTrue(UpdateQuestion.needsAsking(storedChoice: nil))
        XCTAssertFalse(UpdateQuestion.needsAsking(storedChoice: true))
        XCTAssertFalse(UpdateQuestion.needsAsking(storedChoice: false))
    }

    func testNoAutomaticInstallChoice() {
        for text in [UpdateQuestion.title, UpdateQuestion.message, UpdateQuestion.yesButton, UpdateQuestion.noButton] {
            XCTAssertFalse(text.lowercased().contains("automatically install"), text)
            XCTAssertFalse(text.lowercased().contains("download and install"), text)
        }
        XCTAssertTrue(UpdateQuestion.message.contains("always asks before installing"))
        XCTAssertTrue(UpdateQuestion.message.contains(UpdateQuestion.menuToggle), "the question names the menu item that changes it")
    }
}

final class UpdateNoticeTests: XCTestCase {
    private let sparkle = UpdateNotice.sparkleDomain

    func testRefusedUpdatesAlwaysSaySo() {
        for code in [3000, 3001, 3002, 4009] {
            XCTAssertEqual(UpdateNotice.classify(domain: sparkle, code: code, userInitiated: false), .refused, "\(code)")
            XCTAssertEqual(UpdateNotice.classify(domain: sparkle, code: code, userInitiated: true), .refused, "\(code)")
        }
        XCTAssertEqual(UpdateNotice.refused.title, "This update couldn't be checked, so it wasn't installed.")
        XCTAssertTrue(UpdateNotice.refused.offersDetails)
    }

    func testNoConnectionIsAlwaysQuiet() {
        for asked in [false, true] {
            XCTAssertEqual(UpdateNotice.classify(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet, userInitiated: asked), .none)
            for code in [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut, NSURLErrorCannotFindHost] {
                for outer in [1002, 2001] {
                    let offline = NSError(domain: sparkle, code: outer, userInfo: [
                        NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: code),
                    ])
                    XCTAssertEqual(UpdateNotice.classify(offline, userInitiated: asked), .none, "\(outer) \(code)")
                }
            }
        }
        XCTAssertEqual(UpdateNotice.classify(domain: sparkle, code: 1002, userInitiated: false), .none)
        XCTAssertEqual(UpdateNotice.classify(domain: sparkle, code: 1000, userInitiated: true), .couldNotCheck)
        XCTAssertFalse(UpdateNotice.couldNotCheck.offersDetails)
    }

    /// A bad certificate or a missing page is not a lost connection: the
    /// person who asked is told, and a check on its own stays quiet.
    func testBrokenUpdateSiteIsReportedWhenAsked() {
        let badCertificate = NSError(domain: sparkle, code: 2001, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted),
        ])
        let missingPage = NSError(domain: sparkle, code: 2001)
        for error in [badCertificate, missingPage, NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateHasBadDate)] {
            XCTAssertEqual(UpdateNotice.classify(error, userInitiated: true), .couldNotCheck, "\(error)")
            XCTAssertEqual(UpdateNotice.classify(error, userInitiated: false), .none, "\(error)")
        }
    }

    /// Sparkle 2.10.1 wraps a failed signature check in an installation
    /// error (4005); the refusal must still show.
    func testWrappedRefusalStillShows() {
        let wrapped = NSError(domain: sparkle, code: 4005, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: sparkle, code: 3001),
        ])
        XCTAssertEqual(UpdateNotice.classify(wrapped, userInitiated: false), .refused)
        let deeper = NSError(domain: sparkle, code: 4005, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: "Other", code: 1, userInfo: [NSUnderlyingErrorKey: NSError(domain: sparkle, code: 3002)]),
        ])
        XCTAssertEqual(UpdateNotice.classify(deeper, userInitiated: true), .refused)
        XCTAssertEqual(UpdateNotice.classify(NSError(domain: sparkle, code: 4005), userInitiated: true), .none)
    }

    func testFailedInstallShowsNothing() {
        for code in 4000...4008 {
            XCTAssertEqual(UpdateNotice.classify(domain: sparkle, code: code, userInitiated: true), .none, "\(code)")
        }
    }

    func testUpToDateOnlyWhenAsked() {
        XCTAssertEqual(UpdateNotice.classify(domain: sparkle, code: 1001, userInitiated: true), .upToDate)
        XCTAssertEqual(UpdateNotice.classify(domain: sparkle, code: 1001, userInitiated: false), .none)
    }

    /// Sparkle reports a newer version this Mac can't run as "no update" too.
    func testNewerVersionThisMacCannotRunIsNotCalledUpToDate() {
        func found(_ reason: Int, asked: Bool) -> UpdateNotice {
            UpdateNotice.classify(NSError(domain: sparkle, code: 1001, userInfo: [UpdateNotice.noUpdateReasonKey: NSNumber(value: reason)]),
                                  userInitiated: asked)
        }
        XCTAssertEqual((0...5).map { found($0, asked: true) },
                       [.upToDate, .upToDate, .upToDate, .needsNewerMacOS, .notForThisMac, .notForThisMac])
        XCTAssertEqual((0...5).map { found($0, asked: false) }, Array(repeating: .none, count: 6))
    }

    func testEveryShownNoticeIsPlainWords() {
        for notice in [UpdateNotice.refused, .upToDate, .needsNewerMacOS, .notForThisMac, .couldNotCheck] {
            let words = (notice.title ?? "") + " " + (notice.message ?? "")
            XCTAssertFalse(words.contains("/"), words)
            XCTAssertFalse(words.lowercased().contains("error"), words)
            XCTAssertFalse(words.lowercased().contains("sparkle"), words)
        }
        XCTAssertNil(UpdateNotice.none.title)
    }
}

final class UpdateDetailsTests: XCTestCase {
    func testDetailsHoldNoPathsOrKeyMaterial() {
        let underlying = NSError(domain: "NSCocoaErrorDomain", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "The file at /Users/invented/Library/Caches/com.trueconvo.voice-cursor/update.zip couldn't be opened.",
        ])
        let error = NSError(domain: UpdateNotice.sparkleDomain, code: 3001, userInfo: [
            NSLocalizedDescriptionKey: "EdDSA signature does not match. Data of the update file being checked is different than data that has been signed, or the public key and the private key are not from the same set. Signature: aW52ZW50ZWQtc2lnbmF0dXJlLXRoYXQtaXMtbG9uZy1lbm91Z2g= key ~/invented/key file:///private/tmp/x.zip",
            NSUnderlyingErrorKey: underlying,
        ])
        let text = UpdateDetails.text(for: error)
        XCTAssertTrue(text.contains("Error: SUSparkleErrorDomain 3001"))
        XCTAssertTrue(text.contains("Caused by: NSCocoaErrorDomain 4"))
        XCTAssertFalse(text.contains("/Users/invented"), text)
        XCTAssertFalse(text.contains("/private/tmp"), text)
        XCTAssertFalse(text.contains("~/invented"), text)
        XCTAssertFalse(text.contains("aW52ZW50ZWQtc2lnbmF0dXJl"), text)
        XCTAssertTrue(text.contains("<path>"))
        XCTAssertTrue(text.contains("<removed>"))
        XCTAssertTrue(text.contains("signature does not match"))
    }

    func testPathsWithSpacesAreRemovedWhole() {
        for text in [
            "Couldn't open /Users/invented/My Apps/True Convo.app/Contents/Info.plist",
            "Couldn't open file:///Users/invented/My Apps/True Convo.app",
            "Couldn't open:/Users/invented/My Apps/True Convo.app now",
            "Couldn't open '/Users/invented/Sam's Apps/True Convo.app'",
            "Couldn't open ~/My Apps/True Convo.app",
            "Couldn't open /Users/invented/My\nApps/True Convo.app",
            "Couldn't open \"/Users/invented/My \"Apps\" files/True Convo.app\" (4)",
            "Couldn't open “/Users/invented/My ”Apps“ files/True Convo.app” (4)",
        ] {
            let scrubbed = UpdateDetails.scrub(text)
            XCTAssertTrue(scrubbed.hasPrefix("Couldn't open"), scrubbed)
            for part in ["invented", "Apps", "Convo", "Contents"] { XCTAssertFalse(scrubbed.contains(part), scrubbed) }
        }
        XCTAssertEqual(UpdateDetails.scrub("The file “/Users/invented/True Convo.app” is damaged"), "The file “<path>")
    }

    func testWebAddressesAndEncodedRunsWithSlashes() {
        XCTAssertEqual(UpdateDetails.scrub("https://example.invalid/feed/appcast.xml not found (404)"),
                       "https://example.invalid/feed/appcast.xml not found (404)")
        XCTAssertEqual(UpdateDetails.scrub("seal aW52ZW50+/ZWQtc2lnbmF0dXJlLWxvbmc= end"), "seal <removed> end")
    }
}
