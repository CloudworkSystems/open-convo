# Self-Update and Sharing the Mac App

Status: Approved on the owner's yes in the Claude thread, November 29, 2026, 10:31 PM Eastern (2026-11-30 03:31 UTC). Host chosen by the owner on November 30: his own website.

Builder: Claude building sessions. Reviewer: Codex, plus an independent review, per OPEN-CONVO's AGENTS.md. Finish line: under "Finish Line" below.

## In Plain Words

Today the True Convo app is like a cake you can only bake in your own kitchen. You build it on your Mac, and it stays there. To give it to other people, three things have to happen:

1. **Apple's stamp.** Apple checks the app for anything harmful and stamps it, so a stranger's Mac opens it without a scary warning. That needs the $99 Apple Developer account.
2. **A doorbell for updates.** The app checks a small list on the internet now and then. If the list names a newer version, it asks "Update now?" and swaps itself out. Each new version carries your secret seal, so nobody else can sneak in a fake update.
3. **A shelf to put it on.** Somewhere people download it from. You put each new version up by hand. No bot does it.

Nothing here happens on its own. You approve each release, every time.

## What Exists Today

- `apps/mac/scripts/package_app.sh` builds and signs "True Convo.app": ad hoc by default, or with a Developer ID chosen by fingerprint. It refuses a dirty checkout and records `TCSourceCommit`. It never notarizes, uploads or publishes.
- Every signature uses `--timestamp=none`. The test copy signs `ParticipantSupervisor` separately with its own identifier and then the app, without `--deep`. The Developer ID path still signs the whole app with `--deep`.
- The script copies only the main executable, `ParticipantSupervisor` and resources into the bundle. Its bundle check allows no other program file (Mach-O).
- The Desk's `preview-updates.ts` reloads the Desk's web page when a newer build is put up. That covers only the page, not the app.
- There is no app updater, no update feed, no notarization step and no release script. PLAN.md says the old alpha app's release scripts (`cloudwork_systems/true_convo/tca_desktop/scripts`) get rewritten for `apps/mac` at the first release, without signing details.

## What This Plan Adds

**Part 1: notarize (Apple's stamp).**
- Turn on the hardened runtime (`--options runtime`) for the app and every program inside it: the app, `ParticipantSupervisor`, and later the engine helper. Write an entitlements file that lists only what the app uses: microphone, speech, Apple Events if they're used, and nothing broader.
- New script `apps/mac/scripts/notarize_app.sh`, beside `package_app.sh`. It zips the signed app, sends it with `xcrun notarytool submit --keychain-profile <name> --wait`, staples the ticket (`xcrun stapler staple`), then checks with `spctl -a -vv`. The keychain profile holds the Apple credentials. The script never reads, prints or stores them.
- Every release (Developer ID) signature uses a secure timestamp (`--timestamp`): the app, `ParticipantSupervisor`, Sparkle's framework and its helpers, and later the engine helper. Notarization rejects a signature made with `--timestamp=none`. Ad hoc and test-copy builds may keep `--timestamp=none`.
- Signing order is inside out: helpers first, then frameworks, then the app. Never `--deep`. This replaces the `--deep` signing the Developer ID path uses today.

**Part 2: updater (the doorbell).**
- Add Sparkle 2, the standard Mac update library, as a Swift package dependency of `VoiceCursorMac` only, pinned to an exact version.
- `package_app.sh` embeds `Sparkle.framework` in `Contents/Frameworks`, whole: its XPC services (`Installer.xpc`, `Downloader.xpc`), `Autoupdate` and `Updater.app`. It copies the framework with its symbolic links intact (for example `ditto`, never `cp -L` or anything else that follows links). The app's executable gets the rpath `@executable_path/../Frameworks` so it finds the framework at launch.
- All of Sparkle's nested code joins the inside-out signing order: the XPC services, `Autoupdate` and `Updater.app` first, then `Sparkle.framework`, then the app. Each is signed with the hardened runtime and a secure timestamp on the release path.
- The bundle checks that today allow no other Mach-O allow exactly Sparkle's listed programs in `Contents/Frameworks/Sparkle.framework`, and still refuse any other program file.
- Links: the check allows only Sparkle's own versioned-framework links (`Versions/Current` and the top-level aliases for the binary, `Resources`, `XPCServices`, `Autoupdate` and `Updater.app`). Each must be a relative link that resolves to a path inside `Contents/Frameworks/Sparkle.framework`. Every other link anywhere in the bundle is refused, and so is a Sparkle link that is absolute or resolves outside the framework.
- Updates are signed with an EdDSA key (Sparkle's `generate_keys`). The private half stays in the owner's Keychain. Only the public half goes in `Info.plist` (`SUPublicEDKey`). Sparkle refuses an update whose seal doesn't match, and also one that isn't signed by the same Developer ID.
- `SUFeedURL` points at the appcast, an XML list of versions. There are no automatic downloads: the app asks before it installs. The user can turn checking off.
- The test copy ("True Convo Test") gets its own feed, or none, so it can never update itself into the real app.
- New script `apps/mac/scripts/make_release.sh`. It takes a notarized app, makes the zip, signs it with `sign_update`, and writes the appcast entry. It stops there. Uploading is the owner's step.

**Part 3: the shelf.**
- Host: the owner's own website (his pick, November 30). Which domain and service is still open. The suggestion is a static host such as Cloudflare, holding the zip and the appcast. It works while the repo is private. Later options are GitHub Releases (needs a public repo) and a Homebrew cask that points at either one. The Mac App Store is ruled out, because its sandbox blocks typing at the cursor and running the Claude CLI. Uploads are by hand; no bot account touches them.
- The EdDSA private key gets a 1Password backup. Losing it strands every installed copy.
- Version numbers: `CFBundleShortVersionString` for people, plus a `CFBundleVersion` that always goes up, which Sparkle compares.

## What It Leaves Alone

- The Desk's own page-reload check keeps working as it does.
- The Convo Core engine helper (PR #335) gets signed and stapled with the app once it is bundled. Where it lives on a user's Mac is decided in join slice 4, not here.
- No user data moves. Settings, Keychain items and the encrypted store stay where they are across an update, because the bundle ID doesn't change.

## When It Goes Wrong

- **No connection:** the check fails quietly and tries again next time. It never blocks the app.
- **Interrupted download or install:** Sparkle keeps the old app until the new one is fully in place. A half-finished update leaves the old app running.
- **First run:** the app asks once whether to check for updates, and the default is yes.
- **Denied or stuck (bad seal or wrong signer):** the update is refused, and the app shows "This update couldn't be checked, so it wasn't installed." The old app keeps running.
- **Error message:** plain words, plus a "Copy details" button for the log.

## Finish Line

1. The owner builds, notarizes and staples version N on his Mac. A second Mac account, or a fresh Mac, opens it with no warning (`spctl` says "accepted, source=Notarized Developer ID").
2. `codesign -dvv` shows a Timestamp line (a secure timestamp, not "Signed Time") on every nested program: the app, `ParticipantSupervisor`, `Sparkle.framework`, its XPC services, `Autoupdate` and `Updater.app`.
3. The packaged app launches from its bundle, and its updater runs "Check for Updates" against a test feed without error.
4. Version N+1 is put on the shelf by hand. Version N finds it, asks, installs it, and relaunches with settings and Desk data intact.
5. A tampered N+1 (one byte changed) is refused, with the message above.
6. True Convo Test never offers the real app's update.
7. With the network off, version N checks for updates, shows nothing and keeps working; with it back on, the next check finds N+1.
8. Quitting or cutting the network partway through installing N+1 leaves version N opening normally.
9. On a fresh install, the app asks once whether to check for updates, with yes as the default, and doesn't ask again.
10. The refusal message in check 5 is in plain words, and its "Copy details" button copies the log.
11. Packaging keeps Sparkle's framework links (the bundle passes `codesign --verify --strict`), and refuses the bundle when a link planted inside `Sparkle.framework` points outside it, or is absolute.

## Needs the Owner

- A `notarytool` keychain profile he makes himself. (He already has the Apple Developer account, confirmed 2026-11-30.)
- Making the EdDSA key on his Mac. Only he holds it.
- Picking which domain the download page lives on.
- His yes on each release.
