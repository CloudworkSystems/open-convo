import Foundation

/// The first-run question: ask once whether to check for updates, with yes
/// as the default (docs/plans/app-self-update.md, "When It Goes Wrong",
/// first run). There is no automatic-install choice: the app always asks
/// before it installs.
public enum UpdateQuestion {
    /// Sparkle's own setting for automatic checks. Once it is in the app's
    /// settings, the question has been answered and is not asked again.
    public static let automaticChecksKey = "SUEnableAutomaticChecks"

    public static func needsAsking(storedChoice: Any?) -> Bool { storedChoice == nil }

    public static let title = "Check for updates automatically?"
    public static let message = "True Convo can look for a newer version now and then. It always asks before installing one. You can change this later with Check for Updates Automatically in the menu."
    public static let yesButton = "Check Automatically"
    public static let noButton = "Don't Check"
    /// The menu item that turns automatic checks on or off at any time.
    public static let menuToggle = "Check for Updates Automatically"
}

/// The offer to move the app into Applications.
public enum MoveQuestion {
    public static let title = "Move True Convo to your Applications folder?"
    public static let message = "True Convo can only update itself from the Applications folder. It will move itself there and open again."
    public static let moveButton = "Move to Applications"
    public static let notNowButton = "Not Now"
    /// Shown instead when a newer copy is already installed.
    public static let newerTitle = "A newer True Convo is already installed."
    public static let newerMessage = "This is an older copy. Open the one in your Applications folder instead?"
    public static let newerButton = "Open the Newer One"
    public static let failedTitle = "True Convo couldn't move itself."
    public static let failedMessage = "Drag True Convo to the Applications folder in Finder, then open it from there."
}
