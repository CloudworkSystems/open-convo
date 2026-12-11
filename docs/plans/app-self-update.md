# Self-Update and Sharing the Mac App

Status: In progress (November 30, 2026): code pull request opened by a Claude building session. Approved (November 30, 2026): approved on the owner's yes in the Claude thread ("yes", November 30, 2026, 2:01 PM Eastern, 19:01 UTC), covering the plan as it stands at 4676b94. Record of earlier yeses: approved on his yes in the Claude thread, November 29, 2026, 10:31 PM Eastern (2026-11-30 03:31 UTC). Host chosen by him on November 30: his own website. Yes on November 30, 12:11 AM Eastern (05:11 UTC), covering Codex rounds 1 and 2 (commits up to 8807a9e). The 2:01 PM yes covers every change after that: the independent review's two P1 fixes (025c863: the key backup's vault, the test copy's Sparkle), Codex round 3 (1f2e43e: hardened runtime on the release path only), round 4 (53eafee: no automatic install), round 5 (f465710: either credential alone can push an update), round 6 (bbcd69c: a DMG download with a move to Applications, and the split install-failure checks) and round 7 (4676b94: the rejected-update and failed-install checks).

Builder: Claude building sessions. Reviewer: Codex, plus an independent review, per OPEN-CONVO's AGENTS.md. Finish line: under "Finish Line" below.

## In Plain Words

Today the True Convo app is like a cake you can only bake in your own kitchen. You build it on your Mac, and it stays there. To give it to other people, three things have to happen:

1. **Apple's stamp.** Apple checks the app for anything harmful and stamps it, so a stranger's Mac opens it without a scary warning. That needs the $99 Apple Developer account.
2. **A doorbell for updates.** The app checks a small list on the internet now and then. If the list names a newer version, it asks "Update now?" and swaps itself out. Each new version carries two locks: your secret seal and Apple's Developer ID stamp. The app takes an update when either one matches, so you can replace a lost seal using the stamp, or a changed stamp using the seal. That also means either one on its own, in the wrong hands, is enough to push a fake update, so both stay locked away where only you can reach them.
3. **A shelf to put it on.** Somewhere people download it from. You put each new version up by hand. No bot does it. The download is a disk image with an Applications shortcut, and the app offers to move itself into Applications, because a Mac won't let an app update itself while it runs straight from the Downloads folder.

Nothing here happens on its own. You approve each release, every time.

## What Exists Today

- `apps/mac/scripts/package_app.sh` builds and signs "True Convo.app": ad hoc by default, or with a Developer ID chosen by fingerprint. It refuses a dirty checkout and records `TCSourceCommit`. It never notarizes, uploads or publishes.
- Every signature uses `--timestamp=none`. The test copy signs `ParticipantSupervisor` separately with its own identifier and then the app, without `--deep`. The Developer ID path still signs the whole app with `--deep`.
- The script copies only the main executable, `ParticipantSupervisor` and resources into the bundle. Its bundle check allows no other program file (Mach-O).
- The Desk's `preview-updates.ts` reloads the Desk's web page when a newer build is put up. That covers only the page, not the app.
- There is no app updater, no update feed, no notarization step and no release script. PLAN.md says the old alpha app's release scripts (`cloudwork_systems/true_convo/tca_desktop/scripts`) get rewritten for `apps/mac` at the first release, without signing details.

## What This Plan Adds

**Part 1: notarize (Apple's stamp).**
- On the Developer ID release path only, turn on the hardened runtime (`--options runtime`) for the app and every program inside it: the app, `ParticipantSupervisor`, Sparkle's nested code, and later the engine helper. Ad hoc builds (the default local build and True Convo Test) are signed without `--options runtime`, because library validation under the hardened runtime needs a matching team ID, and an ad hoc app has none, so it couldn't load an ad hoc `Sparkle.framework`. No build adds `com.apple.security.cs.disable-library-validation` or any other exception to get around this. Write an entitlements file for the release build that lists only what the app uses: microphone, speech, Apple Events if they're used, and nothing broader.
- New script `apps/mac/scripts/notarize_app.sh`, beside `package_app.sh`. It zips the signed app, sends it with `xcrun notarytool submit --keychain-profile <name> --wait`, staples the ticket (`xcrun stapler staple`), then checks with `spctl -a -vv`. The keychain profile holds the Apple credentials. The script never reads, prints or stores them.
- Every release (Developer ID) signature uses a secure timestamp (`--timestamp`): the app, `ParticipantSupervisor`, Sparkle's framework and its helpers, and later the engine helper. Notarization rejects a signature made with `--timestamp=none`. Ad hoc and test-copy builds keep `--timestamp=none` and no hardened runtime.
- Signing order is inside out: helpers first, then frameworks, then the app. Never `--deep`. This replaces the `--deep` signing the Developer ID path uses today.

**Part 2: updater (the doorbell).**
- Add Sparkle 2, the standard Mac update library, as a Swift package dependency of `VoiceCursorMac` only, pinned to an exact version.
- `package_app.sh` embeds `Sparkle.framework` in `Contents/Frameworks`, whole: its XPC services (`Installer.xpc`, `Downloader.xpc`), `Autoupdate` and `Updater.app`. It copies the framework with its symbolic links intact (for example `ditto`, never `cp -L` or anything else that follows links). The app's executable gets the rpath `@executable_path/../Frameworks` so it finds the framework at launch.
- All of Sparkle's nested code joins the inside-out signing order: the XPC services, `Autoupdate` and `Updater.app` first, then `Sparkle.framework`, then the app. On the release path each is signed with the hardened runtime and a secure timestamp. Ad hoc builds sign them with neither.
- The bundle checks that today allow no other Mach-O allow exactly Sparkle's listed programs in `Contents/Frameworks/Sparkle.framework`, and still refuse any other program file. This covers both the real app's check and the test copy's check.
- Links: the check allows only Sparkle's own versioned-framework links (`Versions/Current` and the top-level aliases for the binary, `Resources`, `XPCServices`, `Autoupdate` and `Updater.app`). Each must be a relative link that resolves to a path inside `Contents/Frameworks/Sparkle.framework`. Every other link anywhere in the bundle is refused, and so is a Sparkle link that is absolute or resolves outside the framework.
- Updates are signed with an EdDSA key (Sparkle's `generate_keys`). The private half stays in the owner's login Keychain. Only the public half goes in `Info.plist` (`SUPublicEDKey`). Sparkle accepts an update signed with the current EdDSA key, or, during a key rotation, one whose app is signed by the current Developer ID. It refuses one where both have changed. So either credential on its own is enough to push an update to every installed copy, and each is guarded as if it were the only lock.
- `SUFeedURL` points at the appcast, an XML list of versions, and must be an `https://` address. The app refuses to start its updater with any other feed address. There are no automatic downloads: the app asks before it installs. The user can turn checking off.
- Sparkle's system profile stays off (`SUEnableSystemProfiling` false, its default), so a check sends nothing beyond what any web request does.
- The test copy ("True Convo Test") runs the same program, so it embeds `Sparkle.framework` the same way as the real app and signs it ad hoc without the hardened runtime, so it builds, loads Sparkle and opens. Its updater is off: its `Info.plist` has no `SUFeedURL`, `SUEnableAutomaticChecks` is false, and it shows no "Check for Updates" item. It can never check for or install any update, the real app's included.
- New script `apps/mac/scripts/make_release.sh`. It takes a notarized app, makes the update zip, signs it with `sign_update`, and writes the appcast entry. It also makes the first-download DMG (the app plus an Applications shortcut), signs it with the Developer ID, notarizes and staples it. It stops there. Uploading is the owner's step.

**Part 3: the shelf.**
- Host: the owner's own website (his pick, November 30). Which domain and service is still open. The suggestion is a static host such as Cloudflare, holding the DMG for first downloads, the update zip and the appcast. The download page offers only the DMG, never the bare zip. It works while the repo is private. Later options are GitHub Releases (needs a public repo) and a Homebrew cask that points at either one. The Mac App Store is ruled out, because its sandbox blocks typing at the cursor and running the Claude CLI. Uploads are by hand; no bot account touches them.
- The EdDSA private key gets a backup in one of the owner's personal 1Password vaults, never the agents' vault "True Convo AI". No script, agent or service account ever reads the key or its backup. Losing it doesn't strand installed copies: an update signed by the current Developer ID can bring in a new EdDSA public key. Anyone who holds the key alone could push code to every copy, so a lost or leaked key is handled by rotating it with the Developer ID, and a lost or leaked Developer ID by rotating it with the key, following the written rotation procedure.
- The Developer ID signing identity stays in the owner's login keychain. No agent reads it. It is the second lock, and on its own it can push an update, so it gets the same care as the EdDSA key. Release signing runs only as a command the owner starts on his Mac.
- Version numbers: `CFBundleShortVersionString` for people, plus a `CFBundleVersion` that always goes up, which Sparkle compares.

## What It Leaves Alone

- The Desk's own page-reload check keeps working as it does.
- The Convo Core engine helper (PR #335) gets signed and stapled with the app once it is bundled. Where it lives on a user's Mac is decided in join slice 4, not here.
- No user data moves. Settings, Keychain items and the encrypted store stay where they are across an update, because the bundle ID doesn't change.

## When It Goes Wrong

- **No connection:** the check fails quietly and tries again next time. It never blocks the app.
- **Interrupted download or install:** Sparkle keeps the old app until the new one is fully in place. A half-finished update leaves the old app running.
- **Install fails at the last step (the new app can't replace the old one):** the install stops and the app isn't relaunched. The old app is untouched and opens normally when the user reopens it. It shows no notice about the failed install on that reopen. The next update check offers the new version again.
- **First run:** the app asks once whether to check for updates, and the default is yes.
- **Denied or stuck (neither the seal nor the signer matches, or the download is damaged):** the update is refused, and the app shows "This update couldn't be checked, so it wasn't installed." The old app keeps running.
- **Error message:** plain words, plus a "Copy details" button for the log. The log never holds key material, seals or file paths.

## Finish Line

1. The owner builds, notarizes and staples version N on his Mac. A second Mac account, or a fresh Mac, opens it with no warning (`spctl` says "accepted, source=Notarized Developer ID").
2. `codesign -dvv` shows a Timestamp line (a secure timestamp, not "Signed Time") on every nested program: the app, `ParticipantSupervisor`, `Sparkle.framework`, its XPC services, `Autoupdate` and `Updater.app`.
3. The packaged app launches from its bundle, and its updater runs "Check for Updates" against a test feed without error.
4. Version N+1 is put on the shelf by hand. Version N finds it, asks, installs it, and relaunches with settings and Desk data intact.
5. A tampered N+1 (one byte changed) is refused, with the message above.
6. True Convo Test never offers the real app's update.
7. With the network off, version N checks for updates, shows nothing and keeps working; with it back on, the next check finds N+1.
8. Cutting the network partway through downloading N+1 leaves version N running and opening normally, and a later check, with the network back, downloads and installs N+1 cleanly.
9. On a fresh install, the app asks once whether to check for updates, with yes as the default, and doesn't ask again.
10. The refusal message in check 5 is in plain words, and its "Copy details" button copies the log, which holds no key material, seal or file path.
11. Packaging keeps Sparkle's framework links (the bundle passes `codesign --verify --strict`), and refuses the bundle when a link planted inside `Sparkle.framework` points outside it, or is absolute.
12. True Convo Test, signed ad hoc without the hardened runtime, builds with `Sparkle.framework` inside, passes its bundle check, opens, and never checks for updates: no request goes to any feed address, and it has no "Check for Updates" item.
    This check doesn't prove Sparkle loads under the hardened runtime. Checks 1 and 3 do: the release build passes `spctl` and launches with Sparkle loaded.
13. The packaged app's `Info.plist` has an `https://` `SUFeedURL` and `SUEnableSystemProfiling` off, and a build with an `http://` feed address is refused.
14. The packaged app's `Info.plist` sets `SUAllowsAutomaticUpdates` and `SUAutomaticallyUpdate` to NO, and neither the first-run prompt nor Sparkle's settings offer automatic install.
15. An N+1 signed with both a wrong EdDSA key and a wrong Developer ID is refused, with the message in check 5, and version N keeps running.
16. **Rejected update:** a corrupted N+1 archive, or one signed wrongly, fails Sparkle's validation before anything is replaced. Version N stays installed, and the update is refused with the message in check 5.
17. The DMG, downloaded through a web browser so the file is quarantined, opens without a warning (`spctl` accepts it). Installed the way a user would, by dragging the app to Applications, version N then finds, installs and relaunches as N+1. Opened straight from the DMG or from Downloads, the app offers to move itself to Applications before it checks for updates.
18. **Failed install:** in a test build, the final step that replaces N with N+1 is made to fail, for example by locking the installed app or making its folder read-only, or with Sparkle's test hooks if it has them. The install stops, the app is not relaunched, the N bundle is intact and opens normally when the user reopens it, no notice about the failed install appears on that reopen, and the next check offers N+1 again.

## Carried To The Build

Findings from this plan's review after Codex round 2. These are requirements for the code pull requests.

1. **Hardened runtime on the release path only** (Codex P1 on #336, round 3). An ad hoc-signed app with the hardened runtime can't load an ad hoc-signed `Sparkle.framework`, because library validation needs a matching team ID. So `package_app.sh` passes `--options runtime` (and `--timestamp`) only when signing with a Developer ID. Ad hoc builds, including True Convo Test, sign every program without `--options runtime`. No build adds `com.apple.security.cs.disable-library-validation`, and the release entitlements stay limited to what the app uses. A test checks that the ad hoc signing commands have no `--options runtime` and the Developer ID ones do. Finish-line check 12 runs on the ad hoc build. Checks 1 and 3 (`spctl` plus the launch test on the release build) prove Sparkle loads under the hardened runtime.
2. **No automatic install** (Codex P1 on #336, round 4). Sparkle 2.4 and later let the user opt into installing updates without asking unless `SUAllowsAutomaticUpdates` is NO, which would break "the app asks before it installs". So the app's `Info.plist` sets `SUAllowsAutomaticUpdates` = NO and `SUAutomaticallyUpdate` = NO, and the first-run permission prompt offers no automatic-install option. A test reads the packaged `Info.plist` and fails if either key is missing or YES. Finish-line check 14 covers it.
3. **Either credential alone can push an update** (Codex P1 on #336, round 5). Sparkle accepts an update when the EdDSA seal matches or, for a rotation, when the app is signed by the current Developer ID. It refuses only when both change. So:
   - A test builds an update signed with a wrong EdDSA key and a wrong Developer ID (a throwaway test identity) and checks that version N refuses it with the "couldn't be checked" message and keeps running. Finish-line check 15 covers it.
   - A short written rotation procedure goes in `apps/mac/` beside the release scripts: how the owner replaces a lost or leaked EdDSA key using a Developer ID-signed update, and how he replaces a changed Developer ID using an EdDSA-signed update, never both in one release. It names no key values and no paths to key material.
   - Storage stays as above: the EdDSA key and its backup only in the owner's personal vault and login keychain, the Developer ID only in his login keychain, with no agent, script or service account access to either.
4. **App Translocation** (Codex P1 on #336, round 6). An app opened straight from an extracted, quarantined ZIP can run from a read-only translocated copy, and Sparkle can't replace it. So:
   - The first download is a notarized, stapled DMG holding the app and an Applications shortcut. `make_release.sh` builds, signs, notarizes and staples it. The ZIP is only the Sparkle update archive, named in the appcast, and the download page never offers it.
   - On launch, when the app runs from outside `/Applications` (translocated, or from the DMG or Downloads), it offers to move itself to Applications and relaunch, and it doesn't start an update check until it runs from there.
   - Finish-line check 17: download the DMG through a browser so it is quarantined, install it the way a user would, then confirm an update from N to N+1 works.
5. **Install-failure checks** (Codex P1 on #336, round 6). Quitting during an install is Sparkle's normal handoff: its installer finishes replacing the app after the app exits, so ending on N+1 there is correct, not a failure. The old quit-during-install check is replaced by two:
   - Cut the network during the download: the app stays on N, and a later check retries cleanly (finish-line check 8).
   - Rejected update: a corrupted or wrongly signed archive fails validation before anything is replaced, so N stays installed and the update is refused with the "couldn't be checked" message (finish-line check 16, renamed in round 7).
6. **A real final-stage install failure** (Codex P1 on #336, round 7). Check 16's archive never reaches the step that replaces the app, so it can't test that step failing. Sparkle's behavior when that step fails: the install stops, the app is not relaunched, and the old N bundle stays in place. So:
   - Finish-line check 18 makes the replacement fail in a test build (a locked or read-only destination, or Sparkle's test hooks if they exist) and confirms: no relaunch, N intact and opening normally when reopened, and the next check offers N+1 again.
   - The app adds no notice of its own about the failed install on the next launch. If Sparkle shows one by itself, the build records its exact words in the pull request and checks they are plain and hold no file path or key material.
7. **`ParticipantSupervisor` in the release app** (Codex P1 on #339, round 3). Approved on the owner's yes in the Claude thread "Build the TCA app self-updater" (December 3, 2026, 9:22 AM Eastern): he was offered "1. Leave the helper out until the app uses it" or "2. Include it now, switched off", and answered "1". The release app does not carry this helper today: it is inactive, and only True Convo Test bundles it ([the contract](../desk-native-participant-contract.md), section 11, "Packaging"). So Part 1's signing rules and finish-line check 2 apply to it from the first release that carries it. Until then, check 2 covers the app and Sparkle's programs. The change that puts the helper in the release app signs it with the Developer ID, the hardened runtime and a secure timestamp, and adds it to the bundle check.

## Needs the Owner

- A `notarytool` keychain profile he makes himself. (He already has the Apple Developer account, confirmed 2026-11-30.)
- Making the EdDSA key on his Mac and backing it up in one of his personal 1Password vaults, never "True Convo AI". Only he holds it.
- Keeping the Developer ID signing identity in his login keychain, where no agent reads it. Either it or the EdDSA key alone can push an update, so both need the same care.
- Picking which domain the download page lives on.
- His yes on each release.
