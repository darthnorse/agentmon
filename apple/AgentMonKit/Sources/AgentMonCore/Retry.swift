public func backoff(attempt: Int) -> Duration {
    min(.seconds(10), .milliseconds(1200) * (1 << min(attempt, 4)))
}

/// Waits between attempts to connect; the wait can be cut short.
@MainActor final class Retry {
    private let delay: (Int) -> Duration
    private var attempt = 0
    private var wait: Task<Void, Never>?

    init(delay: @escaping (Int) -> Duration) {
        self.delay = delay
    }

    func pause() async {
        let duration = delay(attempt)
        attempt += 1
        let wait = Task { _ = try? await Task.sleep(for: duration) }
        self.wait = wait
        await withTaskCancellationHandler { await wait.value } onCancel: { wait.cancel() }
    }

    func skip() { wait?.cancel() }
    func succeeded() { attempt = 0 }
}
