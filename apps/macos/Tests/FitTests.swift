import Foundation

@MainActor
enum FitTests {
    static func run() async throws {
        precondition(FitPreset.allCases.compactMap(\.bytes) == [
            200_000, 500_000, 1_000_000, 5_000_000, 10_000_000, 25_000_000, 50_000_000
        ])
        for (unit, bytes) in zip(FileSizeUnit.allCases, [1_000, 1_000_000, 1_024, 1_048_576]) {
            let custom = FitOptions(preset: .custom, amount: "1", unit: unit)
            precondition(custom.bytes == UInt64(bytes) && !custom.allowResize)
        }
        precondition(FitOptions(preset: .custom, amount: "1,5", unit: .mib).bytes == 1_572_864)
        precondition(FitOptions(preset: .custom, amount: "0.1009", unit: .kb).bytes == 100)
        for value in ["", "0", "0.0001", "1.2.3", "-5", "1e8", "1.", "18446744073709551615"] {
            precondition(FitOptions(preset: .custom, amount: value).validation != nil)
        }
        var options = ImageOptions().fittingOptions()
        precondition(options.fit?.bytes == 200_000 && options.compression == .lossless)
        precondition(options.geometry == .fit(width: 1920, height: 1920))
        options.action = .convert
        options.compression = .adaptive
        precondition(options.forDrop(strong: true).request?.options.adaptive == false)
        precondition(options.request?.options.adaptive == true)
        let files = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(UUID().uuidString)
        let journal = root.appendingPathComponent("journal")
        try files.createDirectory(at: journal, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        let source = root.appendingPathComponent("small.png")
        let bytes = try Data(contentsOf: URL(fileURLWithPath: "specs/fixtures/small.png"))
        try bytes.write(to: source)
        let model = DesktopTests.webReadyModel(bridge: JobBridge(engine: DesktopEngine(stateDir: journal.path)))
        model.setVisible(true)
        await model.submit([source], dropped: false, selection: options)
        try await DesktopTests.waitUntil { model.items.first?.pending == false }
        let item = model.items[0]
        precondition(item.compressionReason?.contains("Transparent") == true && item.imageQuality == nil && item.compressionReason?.contains("lossless") == true)
        guard let path = item.resultPath else { preconditionFailure("\(item)") }
        let output = try Data(contentsOf: URL(fileURLWithPath: path))
        precondition(item.outputBytes == UInt64(output.count) && output.count <= 200_000)
        precondition(options.comparisonOptions(for: item).quality == nil)
        model.perform(.fit, on: item)
        precondition(model.editingItem == item && model.fittingResult)
        model.editingItem = nil
        options.fit = FitOptions(preset: .custom, amount: "0.001")
        model.rerun(item, options: options)
        try await DesktopTests.waitUntil { model.items.count == 2 && model.items.first?.pending == false }
        precondition(model.items.first?.error == "target_unreachable" && model.items.last == item)
        await model.shutdown()
        let current = try Data(contentsOf: source)
        let saved = try Data(contentsOf: URL(fileURLWithPath: path))
        let entries = try files.contentsOfDirectory(atPath: root.path)
        precondition(current == bytes && saved == output && entries.count == 3)
        print("PASS decimal and binary units, 200 KB transparent WebP, adaptive choice and failed fit retention")
    }
}
