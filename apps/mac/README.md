# True Convo for Mac

The desktop app. Today it is the dictation app with its heads-up display:
talk at the cursor in any Mac app, fix a word once and it remembers. It also
carries the native side of the Desk: a window that hosts the Desk from
`apps/desk`, and the process that runs one AI participant for a conversation.

## Parts

- `VoiceCursorCore`, `VoiceCursorMac`: dictation at the cursor and the HUD.
  Recordings are off by default; a fresh install keeps none unless the user
  turns retention on.
- `CorrectionMemory`: remembered corrections ("remember this fix").
- `DeskHost`, `DeskHostWebKit`, `DeskWindowKit`: the Desk inside the app, with
  invented data only so far.
- `ParticipantProcess`, `ParticipantSupervisor`: runs one subscription-backed
  AI participant per conversation run. Not connected to a real model yet.
- `CalendarReader`: reads the Mac's calendars (Google ones included, when the
  account is added under Internet Accounts) through Apple's calendar
  framework, read only. Asks for calendar access only when the Desk's
  calendar views use it.
- `AppUpdate`, `AppUpdateSparkle`: the real app's updater (Sparkle 2), its
  first-run question, the offer to move the app to Applications and its plain
  error messages. Off in True Convo Test and in any build without a feed
  address. How a release is made: [RELEASING.md](RELEASING.md).

## Build and Test (on a Mac)

```sh
swift build -j 2
swift test -j 2
```

Packaging (`scripts/package_app.sh`) builds the Desk from `../desk` into the
app. Signing, notarizing, installing and publishing updates need the owner's
approval each time. `scripts/notarize_app.sh` and `scripts/make_release.sh`
are the owner's own steps for a release ([RELEASING.md](RELEASING.md)).

## Moved From True Convo

Ported from the frozen True Convo repo on October 12, 2026. Its build history,
release notes (which name the owner's signing certificate) and license file
stayed behind. The app keeps the name True Convo and bundle ID `com.trueconvo.voice-cursor`
(owner's decision, October 12), so it replaces the installed True Convo app.
