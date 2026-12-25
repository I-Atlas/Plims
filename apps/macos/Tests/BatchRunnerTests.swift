import Foundation

@MainActor
enum BatchRunnerTests {
    static func run() async throws {
        let files = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let journal = root.appendingPathComponent("journal")
        let output = root.appendingPathComponent("out")
        try files.createDirectory(at: journal, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: output, withIntermediateDirectories: false)
        let bridge = JobBridge(engine: DesktopEngine.configured(stateDir: journal.path, workers: 2, memoryMib: 256))
        var options = ImageOptions()
        options.directory = output
        options.batchRelativeDirectory = ""
        let bytes = try Data(contentsOf: URL(fileURLWithPath: "specs/fixtures/corners.png"))
        var inputs: [BatchInput] = []
        for i in 0..<1000 {
            let folder = root.appendingPathComponent("group-\(i / 50)")
            if i.isMultiple(of: 50) { try files.createDirectory(at: folder, withIntermediateDirectories: false) }
            let file = folder.appendingPathComponent("photo-\(i % 50).png")
            try bytes.write(to: file)
            inputs.append(BatchInput(index: 2 * i + 1, source: file.path, options: options))
        }

        let direct = await bridge.submit(inputs.map(\.source), dropped: false, options: options)
        precondition(direct.error == "capacity" && direct.jobId == nil)
        try await checkBackpressure(bridge, input: inputs[0])
        try await checkPause(bridge, inputs: Array(inputs.prefix(100)), root: root)
        try await checkCancellation(bridge, inputs: inputs, root: root)

        var published: Set<String> = []
        var finished: Set<Int> = []
        await BatchRunner(bridge: bridge).run(inputs, limit: 12) { updates in
            for (index, card) in updates {
                precondition(card.index == index && card.source == inputs[index / 2].source)
                guard !card.pending else { continue }
                precondition(finished.insert(index).inserted && card.outputFormat == .webp)
                precondition(card.inputBytes == UInt64(bytes.count) && card.outputBytes != nil)
                precondition(published.insert(card.resultPath!).inserted)
            }
        }
        precondition(finished.count == 1000 && published.allSatisfy { files.fileExists(atPath: $0) })
        await bridge.shutdown()
        let records = try files.contentsOfDirectory(atPath: journal.path)
        let entries = try files.contentsOfDirectory(atPath: output.path)
        precondition(records.isEmpty && !entries.contains { $0.hasSuffix(".part") })
        for input in inputs {
            let current = try Data(contentsOf: URL(fileURLWithPath: input.source))
            precondition(current == bytes)
        }
        print("PASS 1,000 batch exports, 100 mixed rows, shared capacity, pause, resume and cancellation")
    }

    static func terminal(_ bridge: JobBridge, _ job: UInt64) async throws -> DesktopItem {
        let deadline = ContinuousClock.now + .seconds(15)
        while let item = await bridge.snapshot(job).first {
            if item.status != "pending" { return item }
            precondition(ContinuousClock.now < deadline, "Direct job did not finish")
            try await Task.sleep(for: .milliseconds(2))
        }
        preconditionFailure("Lost another job")
    }

    static func checkBackpressure(_ bridge: JobBridge, input: BatchInput) async throws {
        // Fill the desktop retention limit with finished jobs. No timing
        // assumptions about how quickly a worker can drain the work queue.
        var held: [UInt64] = []
        while held.count < 256 {
            let admission = await bridge.submit([input.source + ".missing"], dropped: false, options: input.options)
            if admission.error == "capacity" { break }
            let id = admission.jobId!
            _ = try await terminal(bridge, id)
            held.append(id)
        }
        precondition(!held.isEmpty && held.count < 256)
        var result: CardItem?
        let task = Task {
            await BatchRunner(bridge: bridge).run([input], limit: 1) { changes in
                result = changes.first?.1
            }
        }
        try await Task.sleep(for: .milliseconds(60))
        precondition(result == nil)
        for id in held { await bridge.forget(id) }
        await task.value
        precondition(result?.status == "published")
    }

    static func checkPause(_ bridge: JobBridge, inputs: [BatchInput], root: URL) async throws {
        var rows = inputs
        let corrupt = root.appendingPathComponent("damaged.png")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "specs/fixtures/corrupt.png"), to: corrupt)
        rows[60] = BatchInput(index: inputs[60].index, source: corrupt.path, options: inputs[60].options)
        var invalid = inputs[90].options
        invalid.directory = corrupt
        rows[90] = BatchInput(index: inputs[90].index, source: inputs[90].source, options: invalid)
        let runner = BatchRunner(bridge: bridge)
        var finished: [Int: CardItem] = [:]
        var paused = false
        let task = Task {
            await runner.run(rows, limit: 4) { updates in
                if !paused {
                    runner.pause()
                    paused = true
                }
                for (index, card) in updates where !card.pending {
                    precondition(finished.updateValue(card, forKey: index) == nil)
                }
            }
        }
        let deadline = ContinuousClock.now + .seconds(15)
        while finished.count < 4 {
            precondition(ContinuousClock.now < deadline, "Active files failed to settle while paused")
            try await Task.sleep(for: .milliseconds(10))
        }
        // Change an undispatched row outside the value snapshot, then run a
        // normal desktop job while the logical batch remains suspended.
        rows[99] = BatchInput(index: inputs[99].index, source: corrupt.path, options: invalid)
        var direct = inputs[0].options
        direct.batchRelativeDirectory = nil
        let other = await bridge.submit([inputs[0].source], dropped: false, options: direct)
        let card = try await terminal(bridge, other.jobId!)
        precondition(card.status == "published" && finished.count == 4)
        await bridge.forget(other.jobId!)
        runner.resume()
        await task.value
        precondition(finished.count == 100 && finished.values.filter { $0.status == "published" }.count == 98)
        precondition(finished[inputs[60].index]?.error == "corrupt_media")
        precondition(finished[inputs[90].index]?.error == "invalid_destination")
        precondition(finished[inputs[99].index]?.source == inputs[99].source)
        precondition(Set(finished.values.compactMap(\.resultPath)).count == 98)
    }

    static func checkCancellation(_ bridge: JobBridge, inputs: [BatchInput], root: URL) async throws {
        let large = root.appendingPathComponent("large.png")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "specs/fixtures/landscape.png"), to: large)
        var rows = inputs
        rows[1] = BatchInput(index: inputs[1].index, source: large.path, options: inputs[1].options)
        let runner = BatchRunner(bridge: bridge)
        var terminal: [Int: CardItem] = [:]
        await runner.run(rows, limit: 2) { changes in
            for (index, card) in changes where !card.pending {
                precondition(terminal.updateValue(card, forKey: index) == nil)
            }
            runner.pause()
            if terminal[inputs[0].index] != nil {
                runner.cancel()
                runner.cancel()
            }
        }
        precondition(terminal.count == rows.count)
        precondition(FileManager.default.fileExists(atPath: terminal[inputs[0].index]!.resultPath!))
        precondition(rows.dropFirst(2).allSatisfy { terminal[$0.index]?.status == "cancelled" })
        precondition(terminal.values.allSatisfy { $0.status == "published" || $0.status == "cancelled" })
    }
}
