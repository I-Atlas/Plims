import Foundation

/// One frozen row from a logical run. Its index survives filtering, removal
/// of other rows, and the engine's per-submission numbering.
struct BatchInput: Sendable {
    let index: Int
    let source: String
    let options: ImageOptions

    func finished(jobID: UInt64 = 0, error: String? = nil) -> CardItem {
        CardItem(jobID: jobID, index: UInt32(index), source: source, phase: "finished",
                 status: error == nil ? "cancelled" : "failed", progress: nil, inputBytes: nil,
                 outputBytes: nil, destination: nil, error: error)
    }
}

extension CardItem {
    init(jobID: UInt64, item: DesktopItem, index: UInt32? = nil) {
        self.init(jobID: jobID, index: index ?? item.index, source: item.source,
                  phase: item.phase, status: item.status, progress: item.progress,
                  inputBytes: item.inputBytes, outputBytes: item.outputBytes,
                  destination: item.destination, error: item.error,
                  inputWidth: item.inputWidth, inputHeight: item.inputHeight,
                  outputWidth: item.outputWidth, outputHeight: item.outputHeight,
                  inputFormat: item.inputFormat, outputFormat: item.outputFormat,
                  inputTransparent: item.inputTransparent, compressionReason: item.compressionReason,
                  imageQuality: item.imageQuality, video: item.video)
    }
}

/// One dispatch loop per run, sharing the normal desktop queue. Each admission
/// carries its own settings and releases its slot as soon as that row settles.
@MainActor
final class BatchRunner {
    private let bridge: JobBridge
    private var paused = false
    private var cancelled = false
    private var suspended: CheckedContinuation<Void, Never>?
    private var stopping: Bool { cancelled || Task.isCancelled }

    init(bridge: JobBridge) { self.bridge = bridge }

    func pause() { paused = true }

    func resume() {
        paused = false
        suspended?.resume()
        suspended = nil
    }

    func cancel() {
        cancelled = true
        resume()
    }

    func run(_ inputs: [BatchInput], limit: Int,
             update: @escaping @MainActor ([(Int, CardItem)]) -> Void) async {
        let limits = Preferences.batchLimitRange
        let slots = min(limits.upperBound, max(limits.lowerBound, limit))
        var next = 0
        var active: [UInt64: BatchInput] = [:]
        var last: [UInt64: DesktopItem] = [:]
        var changes: [Int: CardItem] = [:]
        var nextUpdate = ContinuousClock.now
        var delay = 1
        var sentCancellation = false

        while next < inputs.count || !active.isEmpty {
            let previous = next
            for input in inputs[next...].prefix(slots - active.count) {
                guard !paused && !stopping else { break }
                let admission = await bridge.submit([input.source], dropped: false, options: input.options)
                // Another job may temporarily own every slot. Leave this row
                // undispatched and poll our own jobs before trying it again.
                if admission.error == "capacity" { break }
                if let id = admission.jobId {
                    active[id] = input
                } else {
                    changes[input.index] = input.finished(error: admission.error ?? "worker_failed")
                }
                next += 1
            }

            if stopping {
                if !sentCancellation {
                    sentCancellation = true
                    for id in active.keys { await bridge.cancel(id) }
                }
                // Bound the size of main-actor updates even on a large cancel.
                for input in inputs[next...].prefix(128) {
                    changes[input.index] = input.finished()
                    next += 1
                }
            }

            let admitted = active.count
            for (id, input) in active {
                let snapshot = await bridge.snapshot(id)
                if let item = snapshot.first, item.index == 0 {
                    if last[id] == item { continue }
                    changes[input.index] = CardItem(jobID: id, item: item, index: UInt32(input.index))
                    if item.status == "pending" {
                        last[id] = item
                        continue
                    }
                } else {
                    changes[input.index] = input.finished(jobID: id, error: stopping ? nil : "worker_failed")
                }
                // Only a terminal snapshot determines the outcome, even after
                // cancel. A commit can win the race with cancellation.
                active[id] = nil
                last[id] = nil
                await bridge.forget(id)
            }

            let done = next == inputs.count && active.isEmpty
            let flush = done || (paused && active.isEmpty) || changes.count >= 128
            if !changes.isEmpty && (flush || ContinuousClock.now >= nextUpdate) {
                update(changes.sorted { $0.key < $1.key })
                changes.removeAll(keepingCapacity: true)
                nextUpdate = .now + .milliseconds(80)
            }
            if done { return }
            if paused && active.isEmpty && !stopping {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { suspended = $0 }
                } onCancel: {
                    Task { @MainActor in self.cancel() }
                }
            } else if next == previous && active.count == admitted {
                // Back off for a full queue or a slow encode. Fast exports can
                // refill the window without waiting for the UI refresh tick.
                try? await Task.sleep(for: .milliseconds(delay))
                delay = min(80, delay * 2)
            } else {
                delay = 1
                await Task.yield()
            }
        }
    }
}
