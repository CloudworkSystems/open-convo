import Foundation

/// Runs the updater's dialogs one at a time, when nothing is being dictated.
///
/// A dialog's `runModal` runs a nested run loop inside its caller. Inside a
/// main-queue job, which is where Sparkle calls from, that loop runs no other
/// main-queue or main-actor work, so the dictation key would do nothing until
/// the dialog was answered. A run-loop block is not a main-queue job, so the
/// rest of the app keeps running (as in `DeskTermination.quitAfterAsking`).
@MainActor
public final class QuietMoment {
    private let isBusy: @MainActor () -> Bool
    private let retryEvery: TimeInterval
    private var waiting: [@MainActor () -> Void] = []
    private var retry: Timer?
    private var round = 0
    private var wasBusy = false

    public init(retryEvery: TimeInterval = 1, isBusy: @escaping @MainActor () -> Bool) {
        self.retryEvery = retryEvery
        self.isBusy = isBusy
    }

    public func run(_ work: @escaping @MainActor () -> Void) {
        waiting.append(work)
        schedule()
    }

    /// Drops what hasn't started yet, and every answer still to come
    /// through `untilDropped`.
    public func dropWaiting() {
        waiting = []
        round += 1
    }

    /// `answer`, until the next `dropWaiting`; after that it does nothing.
    /// For a question whose update can end while it is still open.
    public func untilDropped<Choice>(_ answer: @escaping (Choice) -> Void) -> @MainActor (Choice) -> Void {
        let asked = round
        return { [weak self] choice in
            guard let self, self.round == asked else { return }
            answer(choice)
        }
    }

    /// Asks whether the app may close (`ask`), once nothing is being
    /// dictated. Asks again when a recording began meanwhile: closing the
    /// app drops a recording, and `ask` only knows about finished words.
    /// After `dropWaiting` nothing is asked again and no answer is passed on.
    public func askToClose(_ ask: @escaping @MainActor (@escaping @MainActor (Bool) -> Void) -> Void,
                           answer: @escaping @MainActor (Bool) -> Void) {
        run { [self] in
            let asked = round
            ask { [self] mayClose in
                guard round == asked else { return }
                if mayClose, isBusy() { askToClose(ask, answer: answer) } else { answer(mayClose) }
            }
        }
    }

    private func schedule() {
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.next() }
        }
    }

    private func next() {
        guard !waiting.isEmpty, retry == nil else { return }
        let busy = isBusy()
        // Words land a moment after dictation ends, so the first quiet look
        // after a busy one isn't enough.
        if busy || wasBusy {
            wasBusy = busy
            let timer = Timer(timeInterval: retryEvery, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.retry = nil
                    self?.next()
                }
            }
            retry = timer
            RunLoop.main.add(timer, forMode: .default)
            return
        }
        waiting.removeFirst()()
        if !waiting.isEmpty { schedule() }
    }
}
