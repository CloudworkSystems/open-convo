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

    private func schedule() {
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.next() }
        }
    }

    private func next() {
        guard !waiting.isEmpty else { return }
        if isBusy() {
            guard retry == nil else { return }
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
