import DeskHost
import DeskHostWebKit
import Foundation
import TrueConvoIdentity
import WebKit

/// Why the app asks before the Desk's page is closed, left or quit: it
/// holds unsaved work (`.unsaved`), or it gave no answer, so it may
/// (`.noAnswer`). A page that answered clean is never asked about.
public typealias DeskUnsavedWork = DeskWebViewHost.UnsavedWorkReason

extension DeskWebViewHost.UnsavedWorkReason {
    /// For the run log: an identifier only.
    public var logName: String {
        switch self {
        case .unsaved: return "unsaved-work"
        case .noAnswer: return "no-answer"
        }
    }
}

/// Why the Desk was locked. Identifiers only, for the run log.
public enum DeskLockReason: String, Sendable, CaseIterable {
    case menu
    case lockButton = "lock-button"
    case screenLocked = "screen-locked"
    case sessionResigned = "session-resigned"
    case willSleep = "will-sleep"
    case screensSlept = "screens-slept"
}

/// One invented Desk per app run: the in-memory key, the run's store
/// folder, and, while open, the store, the host protocol and the web view.
///
/// States:
/// - `lockedNoStack`: at launch (the join contract's "restart locked"), and
///   after a lock while closed. Nothing is built; unlocking asks the owner.
/// - `open`: the page is shown.
/// - `locked`: the stack is kept but the store refuses and the page is
///   hidden; unlocking asks the owner, then loads a fresh document.
/// - `closed`: the window was closed; the store's writer lock is released.
///   Reopening within the run uses the same folder and key without asking
///   again (a lock signal while closed returns to `lockedNoStack`).
/// - `unavailable(message)`: the Desk cannot open (no Desk in this build,
///   its key is gone, another copy holds the store, an unsafe folder).
///
/// Two ways to keep the store (`Storage`):
/// - `perRunInMemory` (tests and the default): the made-up key lives only in
///   memory (`InventedInMemoryKeyProvider`), so after a quit the next run
///   starts a fresh invented Desk in a new `run-` folder and says why.
/// - `kept` (the app, step 2, PR 2b): one `kept-store` folder whose key is in
///   this Mac's Keychain; every run reopens it. A missing key refuses to open
///   and nothing is regenerated.
/// Earlier folders are left exactly as they were either way.
///
/// Logging is identifiers only: states, reasons, kinds, URL scheme and
/// host. Never page content, never a host event's detail.
///
/// Participants (plan S11; inactive). A session given `makeParticipantLane`
/// makes one lane, on its first stack, and keeps it for the whole run
/// (Codex Q21): each stack's host is built by the lane, attached to it
/// before the page loads (with that stack's own event sink, Codex S7), and
/// let go after its store closes; a lock reaches the lane first, in every
/// state, once per lock request; a verified unlock reaches it after the
/// stack's (section 14, S10 reading 1), only if no lock came since its
/// owner check began, and lands before the page loads; the writes the lane
/// owes get one bounded pass before the dispatch recovery's store work (S9
/// ruling c). The app gives no factory, so its session has no lane and
/// every stack is a v1 host advertising seven operations.
@MainActor
public final class DeskSession {
    public typealias Log = @Sendable (_ event: String, _ detail: String) -> Void

    public enum State: Equatable, Sendable {
        case lockedNoStack
        case open
        case locked
        case closed
        case unavailable(String)

        public var logName: String {
            switch self {
            case .lockedNoStack: return "locked-no-stack"
            case .open: return "open"
            case .locked: return "locked"
            case .closed: return "closed"
            case .unavailable: return "unavailable"
            }
        }
    }

    /// Plain words shown in the window.
    public enum Message {
        public static let keyMissing = "This invented Desk can't open: its made-up key is gone. Nothing was replaced."
        public static let keychainKeyMissing = "The Desk can't open: its key is missing from this Mac's Keychain. Nothing was replaced."
        public static let restored = "The Desk's key is back in this Mac's Keychain. Unlock to open it."
        public static let restoredDeskOnly = "The Desk's key is back in this Mac's Keychain. Unlock to open it. This recovery key doesn't cover dictation history, so that stays locked."
        public static let secondWriter = "The Desk is open in another copy of True Convo."
        public static let bundleMissing = "The Desk isn't in this build of True Convo."
        public static let bundleUnreadable = "The Desk in this build can't be read, so it stays closed."
        public static let unsafeFolder = "The invented Desk's folder isn't a plain folder, so the Desk stays closed. Nothing was changed."
        public static let couldNotOpen = "The invented Desk couldn't open. Nothing was replaced."
        public static let notUnlocked = "Not unlocked. The Desk stays locked."
        public static let quitNote = "Earlier invented Desks can't reopen after quitting; their made-up key lived only in memory."
        public static let earlierVersionsNote = "Invented Desks from earlier versions can't reopen; their made-up key lived only in memory. This Desk's key is in the Keychain."
    }

    public let paths: DeskPaths
    public let bundle: DeskBundleLocation?
    public let info: HostInfo
    /// How the store is kept.
    public enum Storage: Sendable {
        /// A new `run-` folder per app run under an in-memory made-up key.
        case perRunInMemory
        /// The one `kept-store` folder, reopened every run, under `keys`
        /// (the app passes its Keychain provider).
        case kept(any KeyProvider)

        /// The kept store under this Mac's Keychain, scoped to `identity`
        /// (True Convo and True Convo Test never share a key).
        public static func keychain(identity: AppIdentity) -> Storage {
            .kept(KeychainKeyProvider(service: KeychainKeyProvider.service(appKeychainService: identity.keychainService)))
        }
    }

    public let storage: Storage
    /// What the one recovery key also brings back (step 2, PR 4b: the
    /// dictation archive's key). Nil keeps the recovery key the Desk's alone.
    public let recoveryCompanion: (any RecoveryCompanion)?
    /// The run's in-memory key provider (`perRunInMemory`). Never replaced;
    /// gone with the process.
    let keys = InventedInMemoryKeyProvider()
    /// The provider the store opens with.
    var storeKeys: any KeyProvider {
        if case .kept(let keys) = storage { return keys }
        return keys
    }
    var keepsStore: Bool {
        if case .kept = storage { return true }
        return false
    }
    let log: Log

    public private(set) var state: State {
        didSet { if state != oldValue { onChange?() } }
    }
    /// The window's passing notice (a refused unlock, a refused dictation).
    public private(set) var notice: String?
    /// This run's store folder, made on the first unlock.
    public private(set) var runFolder: URL?
    public private(set) var host: DeskWebViewHost?
    public private(set) var store: ProofStore? {
        didSet { if store !== oldValue { onStoreChange?(store) } }
    }
    /// Called on the main actor after `store` changes: the store a stack
    /// opened (before its page loads), then nil once it has closed. The
    /// Claude Code adapter's PR 4b points section 21.4's approval reader
    /// at it (`CurrentStoreApproval`).
    public var onStoreChange: (@MainActor (ProofStore?) -> Void)?
    private var hostProtocol: DeskHostProtocol?
    /// The stack's dictation registry: its set-aside words live here, in
    /// memory only, through a lock; they go when the stack closes.
    private var drafts: DraftBindingRegistry?
    /// Called on the main actor after the set-aside dictation changes.
    public var onHeldDictationChange: (@MainActor () -> Void)?
    /// This run's participant lane: made once, by `makeParticipantLane`,
    /// when the first stack is built, and the same object for every stack
    /// after (Codex Q21). Nil without a factory, as in the app.
    public private(set) var participantLane: (any DeskParticipantLane)?
    private let makeParticipantLane: (@MainActor () -> any DeskParticipantLane)?
    /// Optional gated meeting-rooms WebView lane (True Convo Test only; always `nil` in the real app).
    private let roomsLane: (any DeskRoomsWebViewLane)?
    /// Optional gated build-safe WebView lane (True Convo Test only; always `nil` in the real app).
    private let factoryLane: (any DeskFactoryWebViewLane)?
    /// A close under way for a stack attached to the lane: a second close
    /// waits for it rather than letting that stack go under it.
    private var closingStack: (host: DeskWebViewHost, done: Task<Void, Never>)?
    /// Whether run folders from earlier runs were present when this run's
    /// session was made (they can never reopen).
    public let earlierRunsExisted: Bool
    /// The quit note, after a relaunch: it stays for the whole run, next to
    /// any passing notice.
    public var standingNote: String? {
        guard earlierRunsExisted else { return nil }
        return keepsStore ? Message.earlierVersionsNote : Message.quitNote
    }
    /// What the window's notice line shows: the standing note, then the
    /// passing notice.
    public var displayedNotice: String? {
        let lines = [standingNote, notice].compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Called after every change of `state` or `notice`.
    public var onChange: (@MainActor () -> Void)?
    /// The page's content process ended (the host reloads it once).
    public var onPageStopped: (@MainActor () -> Void)?
    /// A new document began (after a load, reload or recovery).
    public var onPageStarted: (@MainActor () -> Void)?
    /// Asked before a navigation leaves a page that holds unsaved work or
    /// could not say (the reason); true lets it go and whatever the page
    /// held is lost. Unset keeps the page.
    public var confirmLeavingUnsavedWork: (@MainActor (URL?, DeskUnsavedWork) async -> Bool)?
    /// Test seam: stands in for the page's unsaved-work answer (nil: clean).
    var unsavedWorkCheck: (@MainActor () async -> DeskUnsavedWork?)?
    /// Test seam: stands in for `pageIsSavingRuns`'s page read.
    var runSavesCheck: (@MainActor () async -> DeskRunSaves?)?
    /// Test seam: awaited while the Desk is still opening, after the store
    /// work and before the close check that would abandon the open, so a
    /// test can close the window at a known point (nil: no wait).
    var openWillFinish: (@MainActor () async -> Void)?

    private var unlocking = false
    /// Counts lock requests: an unlock or open that saw a lock arrive
    /// meanwhile leaves the Desk locked.
    private var lockRequests = 0
    /// Counts closes: an unlock or open that saw the window close meanwhile
    /// leaves the Desk shut (nothing opens in a window nobody sees).
    private var closeRequests = 0
    /// Whether one of those closes was the app's quit (`close(quitting:)`):
    /// a stack attached while it ran is let go as a quit.
    private var quitRequested = false

    /// `makeParticipantLane` is called at most once per session (one per
    /// app run); nil, the default and the app's choice, keeps the Desk a v1
    /// host. `roomsLane` and `factoryLane` are nil in the real shipping app (True Convo Test only).
    public init(paths: DeskPaths, bundle: DeskBundleLocation?, info: HostInfo, storage: Storage = .perRunInMemory,
                recoveryCompanion: (any RecoveryCompanion)? = nil,
                log: @escaping Log = { _, _ in },
                roomsLane: (any DeskRoomsWebViewLane)? = nil,
                factoryLane: (any DeskFactoryWebViewLane)? = nil,
                makeParticipantLane: (@MainActor () -> any DeskParticipantLane)? = nil) {
        self.paths = paths
        self.recoveryCompanion = recoveryCompanion
        self.storage = storage
        self.bundle = bundle
        self.info = info
        self.log = log
        self.makeParticipantLane = makeParticipantLane
        self.roomsLane = roomsLane
        self.factoryLane = factoryLane
        earlierRunsExisted = !paths.existingRunFolderNames().isEmpty
        state = bundle == nil ? .unavailable(Message.bundleMissing) : .lockedNoStack
    }

    /// `appVersion` from `CFBundleShortVersionString`; `hostBuild` is
    /// `<CFBundleVersion>-desk-<TCDeskSourceCommit>`.
    public static func hostInfo(bundle: Bundle = .main) -> HostInfo {
        func value(_ key: String) -> String? {
            guard let text = bundle.object(forInfoDictionaryKey: key) as? String, !text.isEmpty else { return nil }
            return text
        }
        return HostInfo(appVersion: value("CFBundleShortVersionString") ?? "0.0.0-dev",
                        hostBuild: "\(value("CFBundleVersion") ?? "dev")-desk-\(value("TCDeskSourceCommit") ?? "none")")
    }

    public var keyCustody: String? { store?.keyCustody }
    public var hasStack: Bool { host != nil }
    public var isOpen: Bool { state == .open }

    /// Whether a lock signal (screen lock, fast user switching, sleep) has
    /// anything to lock: the Desk is open, closed within this run (its key
    /// still in memory), or being unlocked; with a participant lane, always,
    /// since the lane is locked in every state (section 14, S11 reading 3).
    public var respondsToLockSignals: Bool {
        state == .open || state == .closed || unlocking || participantLane != nil
    }

    // MARK: Recovery key (step 2, PR 3b)

    /// The kept Desk is open and its recovery key is missing or was never
    /// confirmed as written down: the window asks for one.
    public var needsRecoveryKey: Bool {
        guard keepsStore, state == .open, let store else { return false }
        return !store.recoveryCopyConfirmed || (recoveryCompanion?.needsRecoveryKey ?? false)
    }

    /// Makes a new recovery key (retiring any earlier one) to show once.
    /// Nil when there is no open kept store or the copy could not be
    /// written. The key is never logged.
    public func makeRecoveryKey() -> ProofStore.MadeRecoveryKey? {
        guard keepsStore, state == .open, let store else { return nil }
        do {
            let made = try store.makeRecoveryKey(companion: recoveryCompanion)
            log("desk.recovery-key.made", "durable=\(made.isDurable)")
            onChange?()
            return made
        } catch {
            log("desk.recovery-key.failed", "kind=\(Self.describe(error).kind)")
            return nil
        }
    }

    /// The owner typed back part of the key: the copy in place is noted as
    /// confirmed. False if that could not be written.
    @discardableResult
    public func confirmRecoveryKey() -> Bool {
        guard keepsStore, let store else { return false }
        do {
            try store.confirmRecoveryCopy()
            log("desk.recovery-key.confirmed", "")
            onChange?()
            return true
        } catch {
            log("desk.recovery-key.confirm-failed", "")
            return false
        }
    }

    /// The kept Desk can't open because its Keychain key is missing: the
    /// window offers a restore with the recovery key.
    public var canRestoreWithRecoveryKey: Bool {
        keepsStore && state == .unavailable(Message.keychainKeyMissing)
    }

    public enum RestoreOutcome: Equatable, Sendable {
        case restored
        case malformed
        case wrongKey
        case noRecoveryCopy
        case failed
    }

    /// Puts the Desk's key back from the typed recovery key, then leaves
    /// the Desk locked so the owner unlocks it as usual. Nothing is
    /// replaced on any refusal; the typed key is never logged.
    public func restore(typed text: String) -> RestoreOutcome {
        guard canRestoreWithRecoveryKey, case .kept(let provider) = storage, let keys = provider as? any KeyImporting else {
            return .failed
        }
        let outcome: RestoreOutcome
        var companionRestore: RecoveryCompanionRestore?
        do {
            let recovery = try RecoveryKey(typed: text)
            let folder = try paths.openKeptStoreFolder()
            try ProofStore.restoreKey(directory: folder, recoveryKey: recovery, into: keys)
            outcome = .restored
            // The same key brings back the companion's key, when it covers it.
            if let companion = recoveryCompanion {
                let extra = companion.restore(with: recovery)
                log("desk.recovery-key.companion-restore", "outcome=\(extra.rawValue)")
                companionRestore = extra
            }
        } catch RecoveryError.malformedRecoveryKey {
            outcome = .malformed
        } catch RecoveryError.wrongRecoveryKey {
            outcome = .wrongKey
        } catch RecoveryError.noRecoveryCopy {
            outcome = .noRecoveryCopy
        } catch {
            outcome = .failed
        }
        log("desk.recovery-key.restore", "outcome=\(outcome)")
        if outcome == .restored {
            state = .lockedNoStack
            post(notice: companionRestore == .notCovered || companionRestore == .failed
                 ? Message.restoredDeskOnly : Message.restored)
        }
        return outcome
    }

    public func post(notice text: String?) {
        guard notice != text else { return }
        notice = text
        onChange?()
    }

    // MARK: Unlock

    /// From `lockedNoStack`, `locked` or `unavailable`: asks the owner first.
    /// From `closed`: reopens the same folder with the same key without
    /// asking again within the run. A lock requested while this runs wins.
    public func unlock(verifier: DeskUnlockVerifier) async {
        guard !unlocking, bundle != nil else { return }
        let from = state
        guard from != .open else { return }
        unlocking = true
        defer { unlocking = false }
        let lockRequestsAtStart = lockRequests
        let closeRequestsAtStart = closeRequests
        // The lane's lock epoch as verification begins, for a kept stack
        // and a stack built by this unlock alike: the lane is unlocked only
        // if no lock came anywhere from here through the host's unlock and
        // its own (S10 reading 1; S11 reading 4). Each lock request moves
        // it once (`beginLock`; the host's own step does not lock the lane
        // again), so only a lock requested after this read refuses it.
        let laneEpochAtStart = participantLane?.lockEpoch
        if from != .closed {
            switch await verifier.verify(reason: MacOwnerVerifier.reason) {
            case .verified:
                break
            case .refused:
                log("desk.unlock.refused", "from=\(from.logName)")
                post(notice: Message.notUnlocked)
                return
            case .unavailable(let message):
                log("desk.unlock.unavailable", "from=\(from.logName)")
                post(notice: message)
                return
            }
            guard closeRequests == closeRequestsAtStart else {
                log("desk.unlock.superseded", "from=\(from.logName) now=\(state.logName) reason=window-closed")
                return
            }
            guard lockRequests == lockRequestsAtStart, state == from else {
                log("desk.unlock.superseded", "from=\(from.logName) now=\(state.logName)")
                return
            }
        }
        if notice == Message.notUnlocked || notice == MacOwnerVerifier.unavailableMessage { notice = nil }
        if from == .locked, let host {
            // The host's unlock step, then the lane's (queued inside it,
            // with the epoch read as the owner check began).
            let laneUnlock = await host.unlock(laneEpoch: laneEpochAtStart)
            guard lockRequests == lockRequestsAtStart, state == .locked, self.host === host, !host.isLocked else {
                log("desk.unlock.superseded", "from=locked now=\(state.logName)")
                return
            }
            if let laneUnlock {
                // The lane's unlock lands before the fresh document can ask
                // anything, so the page's first commit finds the lane
                // unlocked and the writes it held go first (S9 ruling c).
                await laneUnlock.value
                guard lockRequests == lockRequestsAtStart, state == .locked, self.host === host, !host.isLocked else {
                    log("desk.unlock.superseded", "from=locked now=\(state.logName)")
                    return
                }
            }
            // Unlock requires a fresh document and bootstrap.
            host.reload()
            state = .open
            log("desk.unlocked", "from=locked")
            return
        }
        await openStack(from: from, lockRequestsAtStart: lockRequestsAtStart, closeRequestsAtStart: closeRequestsAtStart,
                        laneEpochAtStart: laneEpochAtStart)
    }

    /// AssetResolver, ProofStore, event sink, registries, protocol; with a
    /// participant lane, its attach, its unlock (after the owner's check)
    /// and its one bounded pass of the writes it owes; the dispatch
    /// recovery; web view, then the first load.
    private func openStack(from: State, lockRequestsAtStart: Int, closeRequestsAtStart: Int, laneEpochAtStart: Int?) async {
        guard let bundle else { return }
        do {
            let resolver = try bundle.makeResolver()
            let folder: URL
            if let runFolder {
                try paths.validateRunFolder(runFolder)
                folder = runFolder
            } else if keepsStore {
                let existed = paths.keptStoreFolderExists()
                folder = try paths.openKeptStoreFolder()
                runFolder = folder
                log("desk.kept-store.opened", existed ? "existing" : "new")
            } else {
                folder = try paths.makeRunFolder()
                runFolder = folder
                log("desk.run-folder.created", "name=\(folder.lastPathComponent)")
            }
            let store = try ProofStore(directory: folder, keys: storeKeys, seed: .inventedRevisionZero())
            let log = self.log
            let sink = WebKitHostEventSink { event in
                // Identities only: never the event's detail (a dictation
                // final carries text).
                log("desk.host.event", "type=\(event.type) generation=\(event.generation)")
            }
            let connections = ConnectionRegistry()
            let drafts = DraftBindingRegistry()
            // Weak both ways: the registry keeps this callback.
            drafts.onHeldChange = { [weak self, weak drafts] in
                Task { @MainActor in
                    guard let drafts else { return }
                    self?.heldDictationChanged(drafts)
                }
            }
            let lane = participantLaneForThisRun()
            // A lane made just now has seen no lock from before this unlock.
            let laneEpoch = laneEpochAtStart ?? lane?.lockEpoch
            let hostProtocol = lane?.makeHost(store: store, connections: connections, drafts: drafts, info: info, events: sink)
                ?? DeskHostProtocol(store: store, connections: connections, drafts: drafts, info: info, events: sink)
            if let lane {
                guard closeRequests == closeRequestsAtStart else {
                    // As below: nothing is shown and the store goes at once.
                    store.close()
                    log("desk.open.abandoned", "reason=\(abandonReason)")
                    return
                }
                do {
                    // The stack's own host, store, registry and sink (Codex S7).
                    try await lane.attach(host: hostProtocol, store: store, connections: connections, sink: sink)
                } catch {
                    store.close()
                    if closeRequests != closeRequestsAtStart {
                        // The close or quit that came meanwhile refused it.
                        log("desk.open.abandoned", "reason=\(abandonReason)")
                        return
                    }
                    log("desk.open.failed", "reason=participants-attach")
                    state = .unavailable(Message.couldNotOpen)
                    return
                }
                if closeRequests != closeRequestsAtStart {
                    // The window closed, or the app began quitting, during
                    // the attach: the attached stack goes as that close or
                    // quit takes it, then its store; nothing is unlocked.
                    await Self.closeUnshown(hostProtocol, lane: lane, quitting: quitRequested)
                    store.close()
                    log("desk.open.abandoned", "reason=\(abandonReason)")
                    return
                }
                // Attached first, then unlocked (S10 reading 1; S9 ruling c):
                // the writes the lane held for this folder go through this
                // stack. Only after the owner's check, and only if no lock
                // came since it began.
                if from != .closed, let laneEpoch { await lane.unlock(ifNoLockSince: laneEpoch) }
                // Those writes, one bounded pass, before the dispatch
                // recovery's store work below (S9 ruling c). A lock that
                // came during the open keeps the lane locked: then nothing
                // is attempted (Codex Q32).
                await lane.reconcileBeforeStoreWork()
            }
            if await hostProtocol.outstandingMutation != nil {
                let kind: String
                do {
                    kind = Self.logKind(try await hostProtocol.recoverUnresolvedDispatch())
                } catch {
                    kind = "refused"
                }
                log("desk.store.recovery", "kind=\(kind)")
            }
            if let openWillFinish { await openWillFinish() }
            if closeRequests != closeRequestsAtStart {
                // The window closed while the Desk was opening: nothing is
                // shown, and the store's writer lock is released at once. An
                // attached stack goes first, as any close or quit takes it.
                if let lane { await Self.closeUnshown(hostProtocol, lane: lane, quitting: quitRequested) }
                store.close()
                log("desk.open.abandoned", "reason=\(abandonReason)")
                return
            }
            let host = DeskWebViewHost(hostProtocol: hostProtocol, resolver: resolver, eventSink: sink,
                                       frame: CGRect(x: 0, y: 0, width: 1100, height: 700),
                                       participantLane: lane, roomsLane: roomsLane, factoryLane: factoryLane)
            wire(host)
            self.store = store
            self.hostProtocol = hostProtocol
            self.drafts = drafts
            self.host = host
            if lockRequests != lockRequestsAtStart {
                // A lock arrived while the Desk was opening: it stays locked
                // and nothing is loaded.
                state = .locked
                log("desk.locked", "reason=while-opening")
                // That lock request locked the lane already (`beginLock`).
                await host.lock(laneLockedByCaller: true)
                return
            }
            host.load()
            state = .open
            log("desk.opened", "from=\(from.logName) store=\(store.status.rawValue)")
        } catch {
            let (message, kind) = Self.describe(error, keepsStore: keepsStore)
            log("desk.open.failed", "reason=\(kind)")
            state = .unavailable(message)
        }
    }

    /// Why an open was abandoned, for the run log.
    private var abandonReason: String { quitRequested ? "quit" : "window-closed" }

    /// The run's one lane, made by the factory the first time it is needed.
    private func participantLaneForThisRun() -> (any DeskParticipantLane)? {
        if participantLane == nil, let makeParticipantLane { participantLane = makeParticipantLane() }
        return participantLane
    }

    /// A stack attached to the lane but never shown, let go in the close
    /// order (section 14, S10 reading 1), as a quit when the app is quitting.
    private static func closeUnshown(_ hostProtocol: DeskHostProtocol, lane: any DeskParticipantLane, quitting: Bool) async {
        lane.beginShutdown(quitting: quitting)
        await hostProtocol.revokeForShutdown()
        _ = await lane.finishShutdown(quitting: quitting)
        await hostProtocol.closeStore()
        await lane.detach()
    }

    private func wire(_ host: DeskWebViewHost) {
        let log = self.log
        host.onNavigationRefused = { url in log("desk.navigation.refused", Self.describe(url)) }
        host.onNavigationDropped = { url in log("desk.navigation.dropped", Self.describe(url)) }
        host.onContentProcessTerminated = { [weak self] in
            log("desk.page.stopped", "reloading=\(!(self?.host?.isLocked ?? true))")
            self?.onPageStopped?()
        }
        host.onDocumentBegan = { [weak self] connection in
            log("desk.document.began", "generation=\(connection.generation)")
            self?.onPageStarted?()
        }
        host.confirmLeavingUnsavedWork = { [weak self] url, reason in
            guard let self, let ask = self.confirmLeavingUnsavedWork else { return false }
            return await ask(url, reason)
        }
    }

    // MARK: Set-aside dictation

    /// Words the Desk could not place, oldest first. In memory only.
    public var heldDictation: [HeldDelivery] { drafts?.heldDeliveries ?? [] }

    /// Hands one set-aside dictation over once and forgets it. Refused
    /// (nil) unless the Desk is open: a locked Desk shows no words.
    public func takeHeldDictation(_ id: UUID) -> HeldDelivery? {
        guard state == .open, let drafts else { return nil }
        let taken = drafts.takeHeldDelivery(id)
        if taken != nil { log("desk.dictation.held.taken", "remaining=\(drafts.heldDeliveries.count)") }
        return taken
    }

    // MARK: Dictation into the Desk (step 1, PR 2b)

    /// One Desk recording: the host's token and the stack that issued it, so
    /// its words never reach another stack (after a close and reopen).
    public struct DeskRecording: Sendable {
        let token: RecordingToken
        let host: DeskHostProtocol
        /// Whether the host confirmed a draft binding at the start.
        public var hasConfirmedDraft: Bool { token.target != nil }
    }

    /// Begins a Desk recording: captures the draft binding confirmed right
    /// now, if any. Nil unless the Desk is open.
    public func beginDeskRecording() async -> DeskRecording? {
        guard state == .open, let hostProtocol else { return nil }
        let token = await hostProtocol.beginRecording()
        guard state == .open, self.hostProtocol === hostProtocol else { return nil }
        return DeskRecording(token: token, host: hostProtocol)
    }

    /// Hands a Desk recording's final words to the stack that began it:
    /// pushed to its draft, or set aside in memory (a lock, a draft that
    /// went away). Nil when that stack is gone: a close drops the words
    /// (owner decision A).
    public func deliverDeskFinal(_ recording: DeskRecording, text: String) async -> FinalDelivery? {
        guard let hostProtocol, hostProtocol === recording.host else {
            log("desk.dictation.final", "result=stack-gone")
            return nil
        }
        let delivery = await hostProtocol.deliverFinal(recording.token, text: text)
        log("desk.dictation.final", "result=\(Self.logName(delivery))")
        return delivery
    }

    static func logName(_ delivery: FinalDelivery) -> String {
        switch delivery {
        case .delivered: return "delivered"
        case .held(let held): return "held reason=\(held.reason)"
        case .dropped(let reason): return "dropped reason=\(reason.rawValue)"
        }
    }

    /// Test seam: the open stack's registry.
    var draftRegistry: DraftBindingRegistry? { drafts }

    private func heldDictationChanged(_ registry: DraftBindingRegistry) {
        guard drafts === registry else { return }
        log("desk.dictation.held", "count=\(registry.heldDeliveries.count)")
        onHeldDictationChange?()
    }

    // MARK: Lock and close

    /// The synchronous part runs first: the state turns `locked`, so the
    /// window hides the page and shows the overlay, before the host's lock
    /// step and room worker teardown. A lock while closed means the next reopen asks the owner.
    public func lock(reason: DeskLockReason) async {
        let hostToLock = beginLock(reason: reason)
        if roomsLane != nil || factoryLane != nil {
            let rooms = self.roomsLane
            let factory = self.factoryLane
            async let laneCleanup: Void = {
                async let r: Void = { await rooms?.handleWindowClosed() }()
                async let f: Void = { await factory?.handleWindowClosed() }()
                _ = await (r, f)
            }()
            if let hostToLock { await hostToLock.lock(laneLockedByCaller: true) }
            await laneCleanup
        } else if let hostToLock {
            await hostToLock.lock(laneLockedByCaller: true)
        }
    }

    /// The same lock, for lock signals and the menu: the visible part
    /// happens now, without waiting for the main queue (an alert shown from
    /// a task holds it), and the host's lock step and room/factory teardown follow in tasks.
    public func lockNow(reason: DeskLockReason) {
        let hostToLock = beginLock(reason: reason)
        if let hostToLock { Task { await hostToLock.lock(laneLockedByCaller: true) } }
        if let roomsLane { Task { await roomsLane.handleWindowClosed() } }
        if let factoryLane { Task { await factoryLane.handleWindowClosed() } }
    }

    /// The synchronous part of a lock; returns the host whose own lock step
    /// is still to run (with `laneLockedByCaller`: this locked the lane).
    private func beginLock(reason: DeskLockReason) -> DeskWebViewHost? {
        lockRequests += 1
        // The lane's lock first, now, in every state (section 14, S10
        // reading 1): whatever delays the host's own step (`lockNow(reason:)`
        // runs it in a task an alert can hold up) never delays the stop.
        // The only lane lock for this request: the host's step does not
        // repeat it (S11 reading 3, as changed by the follow-through).
        participantLane?.lockNow()
        switch state {
        case .open:
            state = .locked
            log("desk.locked", "reason=\(reason.rawValue)")
            return host
        case .locked:
            // An unlock in flight must not win over this lock.
            return unlocking ? host : nil
        case .closed:
            state = .lockedNoStack
            log("desk.locked", "reason=\(reason.rawValue) closed=true")
            return nil
        case .lockedNoStack, .unavailable:
            return nil
        }
    }

    /// Closes the host (the page is told, the store closes and its writer
    /// lock is released) and drops every reference to the stack. Open
    /// becomes `closed`; locked becomes `lockedNoStack`. An unlock still
    /// asking the owner, or still opening, ends without opening anything.
    ///
    /// With a participant lane: the lane's `beginShutdown(quitting:)` at
    /// once, the host's close in the lane's order (revoke, the lane's
    /// finish within its one bound, the store), then the lane's detach
    /// (section 14, S10 reading 1). `quitting` is the app's quit. A second
    /// close while one runs waits for it.
    public func close(quitting: Bool = false) async {
        closeRequests += 1
        if quitting { quitRequested = true }
        // Begin host/participant shutdown BEFORE waiting for room/factory worker teardown so
        // the Desk immediately stops admitting requests and transitions cleanly (F6).
        let roomsCleanupTask: Task<Void, Never>? = roomsLane.map { lane in
            Task { await lane.handleWindowClosed() }
        }
        let factoryCleanupTask: Task<Void, Never>? = factoryLane.map { lane in
            Task { await lane.handleWindowClosed() }
        }
        guard let host else {
            await roomsCleanupTask?.value
            await factoryCleanupTask?.value
            return
        }
        if let lane = participantLane {
            if let closing = closingStack, closing.host === host {
                await closing.done.value
            } else {
                // The host repeats it, which changes nothing.
                lane.beginShutdown(quitting: quitting)
                let done = Task { @MainActor in
                    await host.close(quitting: quitting)
                    await lane.detach()
                }
                closingStack = (host, done)
                await done.value
                if closingStack?.host === host { closingStack = nil }
            }
        } else {
            await host.close()
        }
        await roomsCleanupTask?.value
        await factoryCleanupTask?.value
        guard self.host === host else { return }
        store?.close()
        self.host = nil
        hostProtocol = nil
        let hadHeld = !heldDictation.isEmpty
        drafts = nil
        store = nil
        if hadHeld { onHeldDictationChange?() }
        let locked = state != .open
        state = locked ? .lockedNoStack : .closed
        log("desk.closed", "locked=\(locked)")
    }

    /// Whether the open page may still hold unsaved work: `.unsaved` when
    /// it says so, `.noAnswer` when it could not answer (the close and quit
    /// questions ask all the same), and nil only when it answered clean or
    /// there is nothing left to lose: the Desk is not open, or a lock or
    /// close came while the page was asked (it took the page's work).
    /// Dictated words the Mac still keeps (set aside, or pushed and not yet
    /// confirmed saved) count as unsaved work in any state with a stack,
    /// locked too, including just after a lock whose own step has not yet
    /// set them aside: closing the stack drops them.
    public func holdsUnsavedWork() async -> DeskUnsavedWork? {
        if host != nil, drafts?.keepsUnsavedWords == true { return .unsaved }
        guard state == .open, let host else { return nil }
        let answer: DeskUnsavedWork?
        if let unsavedWorkCheck {
            answer = await unsavedWorkCheck()
        } else {
            answer = await host.pageHoldsUnsavedWork()
        }
        guard state == .open, self.host === host else { return nil }
        return answer
    }

    /// Where the reply saves stand that the page began when last asked
    /// about unsaved work (step 3 trial, F11): under way, landed, or not
    /// landed. Nil when the Desk isn't open or the page can't say.
    public func pageRunSaves() async -> DeskRunSaves? {
        guard state == .open, let host else { return nil }
        if let runSavesCheck { return await runSavesCheck() }
        return await host.pageRunSaves()
    }

    // MARK: Plain descriptions

    static func describe(_ url: URL?) -> String {
        "scheme=\(url?.scheme ?? "none") host=\(url?.host ?? "none")"
    }

    static func logKind(_ recovery: DispatchRecovery) -> String {
        switch recovery {
        case .nothingOutstanding: return "nothing-outstanding"
        case .inFlight: return "in-flight"
        case .awaitingReconcile: return "awaiting-reconcile"
        case .withdrawn: return "withdrawn"
        }
    }

    static func describe(_ error: Error, keepsStore: Bool = false) -> (message: String, kind: String) {
        switch error {
        case ProofStoreError.keyMissing: return (keepsStore ? Message.keychainKeyMissing : Message.keyMissing, "key-missing")
        case KeyProviderError.unavailable: return (Message.couldNotOpen, "key-unavailable")
        case ProofStoreError.secondWriter: return (Message.secondWriter, "second-writer")
        case is DeskPaths.Failure: return (Message.unsafeFolder, "unsafe-folder")
        case is DeskBundleScanner.ScanError, is BundleManifestError: return (Message.bundleUnreadable, "bundle")
        case let store as ProofStoreError: return (Message.couldNotOpen, "store-\(store)")
        case is DecodingError: return (Message.bundleUnreadable, "bundle-manifest")
        default: return (Message.couldNotOpen, "other")
        }
    }
}
