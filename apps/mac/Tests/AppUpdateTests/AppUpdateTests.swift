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
            XCTAssertEqual(UpdateNotice.classify(domain: sparkle, code: 2001, userInitiated: asked), .none)
            let offline = NSError(domain: sparkle, code: 1002, userInfo: [
                NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet),
            ])
            XCTAssertEqual(UpdateNotice.classify(offline, userInitiated: asked), .none)
        }
        XCTAssertEqual(UpdateNotice.classify(domain: sparkle, code: 1002, userInitiated: false), .none)
        XCTAssertEqual(UpdateNotice.classify(domain: sparkle, code: 1000, userInitiated: true), .couldNotCheck)
        XCTAssertFalse(UpdateNotice.couldNotCheck.offersDetails)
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

    func testEveryShownNoticeIsPlainWords() {
        for notice in [UpdateNotice.refused, .upToDate, .couldNotCheck] {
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
}
