# WhisperKit Local Dictation Engine for Convo Pill

Status: Draft (December 9, 2026): proposed for owner review after local Apple Silicon benchmark.

Builder: an Antigravity building session (`cloudwork-agents[bot]` through
`packages/push-gate`), starting code pull requests only after this plan merges
on the owner's quoted yes and active `apps/mac` claims clear or are coordinated
with the owner. Reviewers: Codex on every pull request, plus an independent
review (GrokBot using a non-Gemini model, or a fresh Claude review standing in
after 60 minutes), as [AGENTS.md](../../AGENTS.md) "Independent reviews" sets
out. Finish line: under "Finish Line" below.

## In Plain Words

Today, `Local Whisper` in the Mac app spawns `/opt/homebrew/bin/whisper` as a
brand-new external command after you stop speaking. That forces a slow cold
start on every dictation, writes temporary plaintext `.wav` and `.whisper/*.txt`
files to disk, and breaks for anyone who has not installed Homebrew `whisper`
in Terminal. Meanwhile, Apple's newest on-device `SpeechAnalyzer` requires
macOS 26 or newer and never saves audio for reprocessing, and Apple's older
`SFSpeechRecognizer` needs periodic restart timers and misses technical words.

This plan adds **WhisperKit** (`argmaxinc/WhisperKit`, MIT, with Apache-2.0
attribution kept for its vendored Hugging Face Hub and Tokenizer files) as a
native Swift/CoreML local dictation engine inside `apps/mac`:

- **Zero Terminal or Homebrew setup:** Whisper runs inside the Mac app on Apple
  Silicon's Neural Engine and GPU across macOS 13 and newer, staying warm in
  memory between dictations and unloading when idle.
- **Zero plaintext temporary files:** Live dictation passes audio strictly in
  memory (`[Float]`), and reprocessing encrypted `.sealed` recordings from
  Archive History writes no `.whisper/*.txt` sidecar files.
- **Zero network during dictation:** Downloading a model is an explicit
  one-time action in Settings (with a plain-English disclosure of what is
  downloaded and from where). Every dictation itself runs with downloads
  switched off and fails closed if the local model or `tokenizer.json` is
  missing.
- **True Convo Test first:** Everything ships behind True Convo Test until the
  owner trial passes; the real app stays untouched until then.

## Benchmark Evidence (Apple Silicon, December 9, 2026)

Before writing this plan, a standalone scratch Swift release binary linking
only the `WhisperKit` library product (pinned at commit
`9f99b5cb6a907730543823ad271b82532782a899`) was benchmarked on Apple Silicon
(Apple M1 Ultra, macOS 26.6.2) against two invented test clips (`4.33s` short
command, `17.83s` technical paragraph). Every transcription run executed inside
macOS `sandbox-exec` with `(deny network*)`, `download: false`, `verbose: false`,
and `Logging.updateLogLevel(.none)`.

| Model (`argmaxinc/whisperkit-coreml`) | Disk Size | 1st-Ever CoreML Compile | Warm Load | 4.33s Clip (Warm) | 17.83s Clip (Warm) | App Peak RAM (Warm) | Emitted Logs | Notes |
| --- | ---: | ---: | ---: | ---: | ---: | --- | ---: | --- |
| `openai_whisper-small.en` **(Recommended default)** | 467.5 MB | 98.3 s (~1.6 min) | 647 ms | 350–383 ms (0.08–0.09x RT) | 1,018–1,036 ms (0.058x RT) | 109 MB phys / 137 MB RSS | 0 | Clean spelling including "WhisperKit"; fastest short-clip latency |
| `distil-whisper_distil-large-v3` *(not shipped)* | 1,448.5 MB | 120.2 s (~2.0 min) | 653 ms | 1,123–1,195 ms (0.26–0.28x RT) | 1,542–1,725 ms (0.09x RT) | 73 MB phys / 113 MB RSS | 0 | Slower than `large-v3-turbo` on both clips and split "Whisper Kit" |
| `openai_whisper-large-v3-v20240930_turbo` *(opt-in high accuracy / multilingual)* | 1,566.7 MB | 479.7 s (~8.0 min) | 1,368 ms | 820–834 ms (0.19x RT) | 1,449–1,453 ms (0.081x RT) | 103 MB phys / 223 MB RSS | 0 | Clean spelling; beats `distil-large-v3` on speed and accuracy |

Key findings baked into the design below:

1. **Small app footprint, zero third-party dylibs:** The standalone release
   binary linking only the `WhisperKit` library product is **3.0 MB** and links
   only Apple system frameworks (`CoreML`, `AVFoundation`, `Accelerate`,
   `CryptoKit`, `NaturalLanguage`, `Network`, etc.). `TTSKit`, `SpeakerKit`,
   `ArgmaxCLI`, and `Vapor` are never compiled or linked.
2. **`Package.resolved` pins `swift-argument-parser` too:** Even though only
   the `WhisperKit` library product is linked, SwiftPM still resolves
   `apple/swift-argument-parser` into `Package.resolved` because WhisperKit's
   top-level manifest declares it for `ArgmaxCLI`. The risk allowlist PR accounts
   for both pins explicitly.
3. **Tokenizer files are not inside `argmaxinc/whisperkit-coreml`:** None of
   the three model folders included `tokenizer.json`. Because WhisperKit's
   `ModelUtilities.loadTokenizer` falls back to downloading from Hugging Face
   when `tokenizer.json` is absent — even when `download: false` is set — our
   Settings downloader must fetch and verify `tokenizer.json` and
   `tokenizer_config.json` inside each local model folder, and our offline
   loader must fail closed before calling `WhisperKit.loadModels()` if either
   file is missing.
4. **First-ever CoreML Neural Engine compile takes minutes, warm loads take ~1s:**
   Running CoreML optimization right after download in Settings (with a clear
   "Optimizing for this Mac…" status and Cancel button) prevents the owner's
   first hotkey dictation from stalling for 1.6 to 8 minutes.
5. **No `~/Documents/huggingface` side effect:** Passing an explicit
   `downloadBase`, `modelFolder`, and `tokenizerFolder` leaves
   `~/Documents/huggingface` untouched.

## Where This Sits

- [PLAN.md](../../PLAN.md) stays the authority on build order. This upgrades the
  local dictation engine in `apps/mac` alongside Step 1 (Pill + Desk) and Step
  2 (Protected Storage).
- **Pull request 1 (this plan)** is docs-only and touches no code or protected
  paths.
- **Pull request 2** updates `.github/scripts/tests/mac-manifest.test.mjs`,
  `.github/risk-allowlist.json`, and `apps/mac/Package.swift` +
  `Package.resolved`, and adds the isolated `WhisperKitDictation` Swift target
  (inactive). Because `.github/` is owner-protected and adding a SwiftPM
  dependency + download host trips the risk hold
  ([risk-review.md](risk-review.md)), PR 2 merges only with the owner's
  approval on GitHub.
- Code pull requests that touch `apps/mac/Package.swift` or
  `apps/mac/Sources/VoiceCursorMac/main.swift` wait until active `apps/mac`
  claims clear or are explicitly coordinated with the owner.

## Finish Line

In **True Convo Test** only (real True Convo app untouched):

1. **Explicit download and optimization:** In Settings, the owner sees a plain
   disclosure of what will be downloaded (`huggingface.co`, exact model name,
   approximate disk size, and one-time optimization notice), clicks **Download
   & Prepare**, sees download progress and then CoreML optimization progress,
   and ends with the model marked Ready — with weights stored in
   `~/Library/Application Support/<AppIdentity>/whisperkit-models/` (never in
   git and never in `~/Documents/huggingface`).
2. **Fast, 100% offline dictation:** With the Mac offline (or verified under
   `sandbox-exec` with `(deny network*)`), pressing the Convo Pill dictation
   shortcut transcribes speech cleanly using the warm in-memory CoreML model
   and pastes or delivers it through the existing Step 1/Step 2 pipeline.
3. **Encrypted archive & zero-disk-temp privacy:** With audio retention off
   (default), no temporary `.wav` and no `.whisper/*.txt` file is written to
   disk. With audio retention on, the recording is sealed under Step 2's
   `SealedRecordings`, and reprocessing that `.sealed` recording from Archive
   History decodes `SealedRecordings.data(of:seal:)` strictly in memory into
   16 kHz mono `[Float]` (never calling `withReadableCopy` and never writing
   plaintext audio to `*.opened-audio/` or `.whisper/*.txt` sidecar files).
4. **Zero-word logging & memory release:** Dictated words never appear in
   `OSLog` or `RunLog`, and `unloadModels()` releases loaded weights after idle
   timeout or provider switch.
5. **All five "When It Goes Wrong" checks pass** in the owner trial below.

## In And Out

**In (PRs 1–4):**

- Pin `argmaxinc/WhisperKit` (MIT; Apache-2.0 attribution notice preserved for
  `ArgmaxCore/External/{Hub,Tokenizers}/`) linking only the `WhisperKit`
  library product.
- Isolated Swift target `apps/mac/Sources/WhisperKitDictation/` (plus unit
  tests `Tests/WhisperKitDictationTests/` using fakes, zero network in CI):
  - Two curated presets: `openai_whisper-small.en` (default, ~468 MB) and
    `openai_whisper-large-v3-v20240930_turbo` (opt-in high-accuracy /
    multilingual, ~1.57 GB).
  - App-identity-scoped model storage under
    `~/Library/Application Support/<AppIdentity>/whisperkit-models/` (keeping
    True Convo Test isolated from the real app).
  - Atomic download + staging directory (`.staging-<id>`) that fetches both
    CoreML weights (`argmaxinc/whisperkit-coreml`) and the matching tokenizer
    files (`tokenizer.json`, `tokenizer_config.json`, `vocab.json`,
    `merges.txt`, `special_tokens_map.json`, `added_tokens.json`), runs
    sequential `prewarmModels()` CoreML optimization, and renames into place
    only when complete.
  - Strict fail-closed local validator run before every `WhisperKit.init` /
    `loadModels()` checking that all required `.mlmodelc` bundles and tokenizer
    files exist inside the resolved model folder without symlinks escaping it.
  - Post-stop in-memory transcription (`transcribe(audioArray: [Float])`) fed
    from Convo Pill's existing `AVAudioEngine` tap (preserving channel
    selection, waveform meter, `SilentRecordingPolicy`, and `StopTailPolicy`),
    with `concurrentWorkerCount: 1`, `verbose: false`, and
    `Logging.updateLogLevel(.none)`.
  - Encrypted archive `.sealed` reprocessing support in `ArchiveHistoryWindow`.
  - Explicit idle-unload timer (default 15 minutes) and unload on provider
    change or app quit.
  - Settings UI controls for Download & Prepare, Cancel, Delete Model, and
    status display in True Convo Test only.

**Follow-up (PR 5, optional after PR 4 trial passes):**

- Rolling ~1-second live preview mode built on `transcribe(audioArray:)` over
  Convo Pill's own `AVAudioEngine` tap, gated behind a Settings switch.

**Out, on purpose:**

- Linking `TTSKit`, `SpeakerKit`, `ArgmaxOSS`, `ArgmaxCLI`, `Vapor`, or
  `ResultWriter`.
- Handing microphone ownership to WhisperKit's `AudioStreamTranscriber`.
- Shipping `distil-whisper_distil-large-v3` (slower and less accurate than
  `large-v3-turbo` in benchmark).
- Committing any model weights to git or storing them in
  `~/Documents/huggingface`.
- Automatic/silent background model downloads at app launch or on hotkey press.
- Removing the existing Apple On-Device or external Local Whisper providers
  until WhisperKit proves itself in daily use.

## Safety And Privacy Model

1. **Hard separation between download and dictation:** Network access to
   `huggingface.co` is triggered **only** by an explicit click on **Download &
   Prepare** in Settings. Every dictation initializes WhisperKit with
   `download: false`, an explicit local `modelFolder`, and an explicit
   `tokenizerFolder`.
2. **Fail-closed offline tokenizer verification:** Because WhisperKit's
   `ModelUtilities.loadTokenizer` falls back to Hugging Face when
   `tokenizer.json` is absent or unreadable, `WhisperKitModelStore.validate()`
   verifies `MelSpectrogram.mlmodelc`, `AudioEncoder.mlmodelc`,
   `TextDecoder.mlmodelc`, `tokenizer.json`, and `tokenizer_config.json` (and
   validates `tokenizer.json` / `tokenizer_config.json` are readable non-empty
   JSON files inside the resolved model root with no symlink escape) *before*
   constructing `WhisperKit`. Any missing or damaged file refuses cleanly with
   zero network attempts.
3. **Zero plaintext audio or transcript sidecars:** Non-retained live
   dictation keeps 16 kHz mono `[Float]` samples strictly in memory and discards
   them as soon as transcription finishes. Retained recordings continue through
   Step 2's `SealedRecordings` custody; WhisperKit reprocessing reads decrypted
   bytes strictly in memory via `SealedRecordings.data(of:seal:)`, decodes WAV
   and FLAC directly from memory into 16 kHz mono `[Float]` using macOS
   `AudioToolbox` (`AudioFileOpenWithCallbacks` + `ExtAudioFileWrapAudioFileID`),
   never calls `withReadableCopy`, and creates neither temporary plaintext audio
   files in `*.opened-audio/` nor `.whisper/*.txt` sidecar files.
4. **Zero-word logging:** `WhisperKitConfig(verbose: false, logLevel: .none)`,
   `Logging.updateLogLevel(.none)`, and `DecodingOptions(verbose: false)` are
   enforced centrally inside `WhisperKitDictation` so dictated words never hit
   `OSLog` or `RunLog`.
5. **Risk review and manifest protection:**
   - `.github/scripts/tests/mac-manifest.test.mjs` is updated narrowly to parse
     and pin approved external `dependencies:` in `apps/mac/Package.swift`
     (exact URL + pinned commit revision only, no floating branches/ranges),
     while keeping every existing guard (`exclude:`, `sources:`, `unsafeFlags`,
     `#if`, `ProcessInfo`, participant-path allowlist, and test-target checks)
     strictly enforced.
   - `.github/risk-allowlist.json` adds:
     - Dependencies: `whisperkit` (MIT + vendored Apache-2.0 notices) and
       `swift-argument-parser` (Apache-2.0, resolved in `Package.resolved` for
       WhisperKit's unused CLI target, not linked by `VoiceCursorMac`).
     - Host: `huggingface.co` (user-triggered model downloads in Settings only;
       any additional literal download host referenced in code is named in PR 2
       so `.github/risk-allowlist.json` is updated once, and the Settings
       disclosure notes that Hugging Face Hub and its file CDN serve the model
       weights).
   - No new macOS entitlements or permissions are added (microphone permission
     is already owned by Convo Pill).

## When It Goes Wrong

Every failure state keeps the app usable, leaves existing models and the
encrypted dictation archive untouched, and speaks plain English:

1. **No connection:**
   - *During dictation:* Dictation does not need the internet. If the selected
     model is already downloaded and prepared, dictation works identically
     offline. If no model is downloaded yet, `ProviderReadiness` blocks start
     before recording and tells the owner: *"Built-in Whisper needs a one-time
     model download in Settings first."*
   - *During Settings download:* If the Mac is offline or Hugging Face is
     unreachable, the download stops cleanly, removes its `.staging-*` folder,
     keeps any previously working model untouched, and shows: *"Couldn't
     download the speech model. Check your internet connection and try again."*
2. **Interrupted (quit, crash, sleep, or Cancel mid-download / mid-compile / mid-dictation):**
   - *Mid-download or mid-optimization:* All files download into a `.staging-*`
     folder and move into place only after every required file and
     `tokenizer.json` passes validation. If cancelled, crashed, or quit midway,
     the next launch sweeps leftover `.staging-*` folders automatically, never
     leaving a half-installed model marked Ready, and never replacing an
     already-working model.
   - *Mid-dictation:* Cancelling or quitting cancels the in-flight
     transcription task, discards in-memory `[Float]` buffers, and unloads the
     model cleanly with no orphaned background process.
3. **Empty or first run:**
   - Before any WhisperKit model is downloaded, Settings clearly shows each
     model's size and one-time optimization note alongside a **Download &
     Prepare** button (plus a one-line disclosure: *"Downloads once from Hugging
     Face (`argmaxinc/whisperkit-coreml` + tokenizer). After that, dictation is
     100% offline."*). If the owner picks Built-in Whisper before downloading,
     the menu and pill say *"Download a Whisper model in Settings to start"*
     and offer an easy way to open Settings.
4. **Denied, damaged, or stuck:**
   - *Microphone denied:* Handled by Convo Pill's existing microphone check;
     WhisperKit is never started.
   - *Missing or damaged local model / `tokenizer.json`:* The offline validator
     refuses to load before touching WhisperKit (zero silent network fallback)
     and shows: *"This speech model is incomplete or damaged. Delete and
     re-download it in Settings, or switch to Apple On-Device."*
   - *Low disk space before download:* Checks available volume space before
     starting (requiring at least 2x the model's disk size for download +
     CoreML cache headroom) and refuses upfront with a plain message instead of
     filling the disk.
   - *Stuck download, compile, or transcription:* Settings shows an active
     **Cancel** button during download and optimization; dictation
     transcription enforces a bounded timeout (e.g., 30 seconds for short
     clips, scaled by clip length) so the pill can never wedge, and the owner
     can always switch back to Apple On-Device or quit with Command-Q.
5. **The error message:** Plain words stating what happened and the next step
   (download, retry, delete and re-download, or switch engine) — never raw
   CoreML error codes, Hugging Face HTTP dumps, JSON parse traces, or internal
   sandbox paths.

## Pull Requests, In Order

1. **PR 1 — Plan (this pull request, docs-only):** Adds
   `docs/plans/whisperkit-local-dictation.md`. Merges on the owner's quoted
   yes.
2. **PR 2 — Manifest gate, risk allowlist, and isolated `WhisperKitDictation`
   target (inactive; owner approval on `.github/`):**
   - Updates `.github/scripts/tests/mac-manifest.test.mjs` (pinned external
     SwiftPM dependencies allowed with exact revision check),
     `.github/risk-allowlist.json` (`whisperkit`, `swift-argument-parser`,
     `huggingface.co`), and `apps/mac/Package.swift` + `Package.resolved`.
   - Adds `apps/mac/Sources/WhisperKitDictation/` (model catalog,
     `AppIdentity`-scoped store, atomic staging + launch sweep, fail-closed
     offline validator, zero-word-logging config builder, in-memory `[Float]`
     runner protocol + WhisperKit implementation, idle unload manager, and
     Apache-2.0 third-party notice file) and
     `apps/mac/Tests/WhisperKitDictationTests/` (100% offline unit tests using
     fakes).
   - Not yet wired into `VoiceCursorMac` (`main.swift` untouched).
3. **PR 3 — Post-stop dictation, archive reprocessing, and Settings UI (True
   Convo Test only):**
   - Adds `whisperKit` provider case gated to `AppIdentity.current.isTest`
     (hidden in the real app), Settings **Download & Prepare / Cancel / Delete**
     controls with plain-English disclosure, `ProviderReadiness` integration,
     in-memory `[Float]` capture handoff on stop, and encrypted `.sealed`
     reprocessing in `ArchiveHistoryWindow`.
   - Keeps `main.swift` edits narrow by delegating logic to
     `WhisperKitDictation`.
4. **PR 4 — Owner Trial and Real-App Switch-On:**
   - Runs every check in the Owner Trial Outline below in True Convo Test,
     records results in `docs/plans/whisperkit-local-dictation-owner-trial.md`,
     and removes the True Convo Test gate on the owner's yes.
5. **PR 5 (Optional follow-up) — Rolling Live Preview:**
   - Adds opt-in ~1-second rolling live preview fed by Convo Pill's
     `AVAudioEngine` tap, preserving `StopTailPolicy` and
     `SilentRecordingPolicy`.

## Proofs

- **Local benchmark (completed Dec 9, 2026):** Confirmed `small.en` (350–383 ms
  short clip, 1.02s 18s clip, 647 ms warm load, 109 MB peak phys RAM) and
  `large-v3-turbo` (820–834 ms short clip, 1.45s 18s clip, 1.37s warm load, 103
  MB peak phys RAM) both pass cold + warm inside `sandbox-exec` with
  `(deny network*)` and `0` emitted log messages.
- **CI unit tests (PR 2 & PR 3, zero network):**
  - `mac-manifest.test.mjs` proves unpinned dependencies, `exclude:`,
    `sources:`, `#if`, and unauthorized participant-path links are still
    rejected.
  - `WhisperKitDictationTests` proves: fail-closed refusal when any `.mlmodelc`
    or `tokenizer.json` / `tokenizer_config.json` is missing or symlinked
    outside the model root; atomic staging and launch sweep of `.staging-*`;
    in-memory `AudioToolbox` decoding of WAV and FLAC `Data` buffers into
    16 kHz mono `[Float]` without creating any temp file; low-disk-space
    refusal; bounded transcription timeout; mid-dictation cancellation cleanup;
    idle-unload timer; zero-word logging config enforcement; and `AppIdentity`
    isolation between True Convo and True Convo Test.
- **Scripted zero-network integration check (local Mac, PR 3):** Runs the
  production `WhisperKitDictation` loader and transcriber against an invented
  WAV inside `sandbox-exec` `(deny network*)`, verifying exit 0, expected words,
  zero files written to `temporary-recordings/` or `.whisper/`, and zero
  touching of `~/Documents/huggingface`.
- **Owner Trial (PR 4)** below.

## Owner Trial Outline

In **True Convo Test** only (real True Convo app untouched; covers every
behavior promised in "When It Goes Wrong"):

1. **First-run empty state:** Pick Built-in Whisper before downloading any
   model; verify the menu/pill refuses cleanly with a plain prompt to open
   Settings and records nothing.
2. **Offline download refusal:** Turn off Wi-Fi/Ethernet, open Settings, click
   **Download & Prepare**, and verify it fails cleanly with *"Couldn't download
   the speech model. Check your internet connection and try again."*, leaves no
   `.staging-*` folder behind, and keeps any previously working model intact.
3. **Low-disk-space refusal:** Using True Convo Test's test-only low-disk
   override (or simulated volume check in Settings test mode), click **Download
   & Prepare** and verify it refuses upfront with a plain low-disk message
   before starting any download.
4. **Download & Prepare with disclosure:** Reconnect to the internet, confirm
   the Settings disclosure names Hugging Face, model size, and one-time
   optimization time, click **Download & Prepare** on `small.en`, verify
   download progress -> optimization progress -> Ready, and confirm files sit
   under `~/Library/Application Support/.../whisperkit-models/` (and
   `~/Documents/huggingface` does not exist).
5. **Offline dictation:** Turn off Wi-Fi/Ethernet (or run under network-denied
   check), dictate an invented sentence via the Convo Pill hotkey, verify fast
   (<1s) accurate delivery, and verify no temporary `.wav` or `.whisper/*.txt`
   file was created when audio retention is off.
6. **Encrypted archive reprocessing (zero temp audio):** Turn on audio
   retention for one invented dictation (FLAC or WAV), confirm the recording is
   sealed (`.sealed`), reprocess it in Archive History with Built-in Whisper,
   and confirm neither a `.whisper/*.txt` sidecar nor any plaintext audio file
   inside the `*.opened-audio/` temp folder is created.
7. **Zero-word logs & idle unload:** Check `RunLog` and `OSLog` to verify none
   of the invented dictated words appear; switch provider or wait past idle
   timeout and verify `unloadModels()` releases loaded weights without logging
   words.
8. **Interrupted download & mid-dictation cancel/quit:**
   - Start downloading `large-v3-turbo` and click **Cancel** (and once
     force-quit mid-download), reopen True Convo Test, and verify `.staging-*`
     is swept and `small.en` still works.
   - Start a dictation and cancel/quit (`Command-Q`) mid-transcription; verify
     the app quits cleanly with no orphaned process, no temporary `.wav`, and
     reopens cleanly.
9. **Microphone denied:** Temporarily deny Microphone permission for True Convo
   Test in macOS Privacy settings, press the dictation hotkey, verify the
   existing plain microphone-denied message appears without starting WhisperKit,
   and restore permission.
10. **Damaged local model (`tokenizer.json` missing) & bounded timeout:**
    - Rename `tokenizer.json` inside the test model folder and attempt
      dictation: verify it fails closed with *"This speech model is incomplete
      or damaged. Delete and re-download it in Settings, or switch to Apple
      On-Device."* and makes zero network requests. Restore `tokenizer.json`.
    - Trigger True Convo Test's bounded transcription-timeout test hook: verify
      transcription stops cleanly at the timeout with a plain message, the pill
      recovers without wedging, and switching to Apple On-Device or quitting
      with `Command-Q` still works.
11. **Plain error wording, delete model & real app untouched:** Confirm every
    failure message above is plain English (no raw CoreML codes, HTTP dumps, or
    internal paths), delete the test model from Settings and verify disk space
    is reclaimed, and confirm the real True Convo app is unchanged.

— Antigravity, CONVO-CORE project, thread "WhisperKit local dictation scout"
