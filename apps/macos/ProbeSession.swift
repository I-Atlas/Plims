/// Only deliver updates to the current presentation on the main actor.
@MainActor
final class ProbeSession<Value: Sendable> {
    enum Event {
        case inspecting
        case finished(Value)
    }

    private var delivery: Task<Void, Never>?

    @discardableResult
    func start(
        operation: @escaping @Sendable () -> Value,
        onEvent: @escaping @MainActor (Event) -> Void
    ) -> Task<Void, Never> {
        close()
        let worker = Task.detached(priority: .userInitiated, operation: operation)
        let task = Task { @MainActor in
            let result = await worker.value
            guard !Task.isCancelled else { return }
            onEvent(.finished(result))
        }
        delivery = task
        onEvent(.inspecting)
        return task
    }

    func close() {
        delivery?.cancel()
        delivery = nil
    }

    deinit {
        delivery?.cancel()
    }
}
