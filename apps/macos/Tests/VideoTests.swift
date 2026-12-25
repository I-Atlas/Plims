import Foundation
import VideoToolbox

@MainActor
enum VideoTests {
    static func run() async throws {
        let files = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let journal = root.appendingPathComponent("journal")
        let output = root.appendingPathComponent("out")
        try files.createDirectory(at: journal, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: output, withIntermediateDirectories: false)
        let clips = try await VideoFixtures.make(in: root.appendingPathComponent("inputs"))
        let sources = [clips.image, clips.silent, clips.rotated, clips.corrupt, clips.hdr, clips.long]
        let originals = try sources.map { try Data(contentsOf: $0) }
        let bridge = JobBridge(engine: DesktopEngine(stateDir: journal.path))
        var video = VideoOptions()
        video.directory = output
        video.nameTemplate = "{name}-{width}x{height}.{ext}"
        let planner = BatchPlanner(memoryMib: 256)
        let export = ImageOptions().forVideo(video).batchExport
        let preview = planner.preview(source: clips.rotated.path, export: export)
        precondition(preview.path == output.appendingPathComponent("rotated-180x320.mp4").path, "Preview: \(preview)")
        precondition(planner.preview(source: clips.hdr.path, export: export).error == "hdr_unsupported")
        let entries = try files.contentsOfDirectory(atPath: output.path)
        precondition(entries.isEmpty)

        let hdr = try await submit(clips.hdr, video, bridge)
        precondition(hdr.error == "hdr_unsupported" && hdr.destination == nil)
        let silent = try await submit(clips.silent, video, bridge)
        let hardware = supportsH264(hardware: true)
        let software = supportsH264(hardware: false)
        let available = hardware || software
        var published: Set<String> = []
        if available {
            guard let path = silent.destination else { preconditionFailure("Silent export: \(silent)") }
            let info = try await VideoFixtures.inspect(URL(fileURLWithPath: path))
            precondition(info.width == 320 && info.height == 180 && info.codec == "avc1")
            precondition(info.audioCount == 0 && info.times.count == 60 && abs(info.duration - 2) < 0.05)
            precondition(info.primaries == "ITU_R_709_2" && info.transfer == "ITU_R_709_2")
            precondition(silent.video?.encoder?.isEmpty == false)
            published.insert(path)
        } else {
            precondition(silent.destination == nil && silent.error == "encoder_unavailable", "\(silent)")
            print("UNAVAILABLE H.264 encoder. Requiring typed failures for video rows.")
        }

        for useHardware in [true, false] {
            var forced = video
            forced.container = .mov
            forced.acceleration = useHardware ? .hardware : .software
            forced.fps = 15
            forced.audio = .remove
            let result = try await submit(clips.rotated, forced, bridge)
            if useHardware ? hardware : software {
                guard let path = result.destination else { preconditionFailure("Forced encoder: \(result)") }
                precondition(result.video?.encoder?.hasSuffix(useHardware ? "Hardware" : "Software") == true)
                precondition(result.outputFormat == .mov && published.insert(path).inserted)
                let info = try await VideoFixtures.inspect(URL(fileURLWithPath: path))
                precondition(info.audioCount == 0 && info.times.count == 30 && abs(info.duration - 2) < 0.05)
            } else {
                let failure = useHardware ? "hardware_unavailable" : "software_unavailable"
                precondition(result.error == failure && result.destination == nil, "\(result)")
            }
        }

        var images = ImageOptions()
        images.directory = output
        images.batchRelativeDirectory = ""
        var movies = images.forVideo(video)
        movies.batchRelativeDirectory = ""
        let inputs = [
            BatchInput(index: 0, source: clips.corrupt.path, options: movies),
            BatchInput(index: 1, source: clips.rotated.path, options: movies),
            BatchInput(index: 2, source: clips.image.path, options: images)
        ]
        var results: [Int: CardItem] = [:]
        await BatchRunner(bridge: bridge).run(inputs, limit: 2) { changes in
            for (index, card) in changes where !card.pending {
                precondition(results.updateValue(card, forKey: index) == nil)
            }
        }
        precondition(results.count == 3 && results[0]?.error == "corrupt_media", "Batch: \(results)")
        precondition(results[2]?.outputFormat == .webp && results[2]?.status == "published")
        published.insert(results[2]!.resultPath!)
        if available {
            guard let card = results[1], let path = card.resultPath else { preconditionFailure("Rotated: \(results)") }
            precondition(path == preview.path && card.video?.input.variable == true)
            let info = try await VideoFixtures.inspect(URL(fileURLWithPath: path))
            let original = try await VideoFixtures.inspect(clips.rotated)
            precondition(info.width == 180 && info.height == 320 && info.codec == "avc1")
            precondition(info.audioCount == 1 && info.audioCodec == "aac " && abs(info.audioStart) < 0.05)
            precondition(abs(info.duration - 2) < 0.05 && abs(info.audioDuration - info.duration) < 0.05)
            precondition(info.times.count == original.times.count)
            precondition(zip(info.times, original.times).allSatisfy { abs($0 - $1) < 0.005 })
            published.insert(path)
        } else {
            precondition(results[1]?.error == "encoder_unavailable" && results[1]?.resultPath == nil)
        }

        var fit = video
        fit.fit = FitOptions(preset: .custom, amount: "0.001", unit: .kb, allowResize: true)
        let impossible = try await submit(clips.rotated, fit, bridge)
        precondition(impossible.error == "target_unreachable" && impossible.destination == nil, "\(impossible)")
        fit.fit = FitOptions(preset: .mb10)
        let fitted = try await submit(clips.rotated, fit, bridge)
        if available {
            guard let path = fitted.destination, let count = fitted.outputBytes else { preconditionFailure("Fit: \(fitted)") }
            let actual = try Data(contentsOf: URL(fileURLWithPath: path))
            precondition(count == actual.count && count <= 10_000_000 && published.insert(path).inserted)
            let info = try await VideoFixtures.inspect(URL(fileURLWithPath: path))
            precondition(info.audioCount == 1 && info.width == 180 && info.height == 320)
            print("PASS 10 MB movie with audio, \(count) bytes")
        } else {
            precondition(fitted.error == "encoder_unavailable" && fitted.destination == nil)
        }

        let cancelled = try await submit(clips.long, video, bridge, cancel: true)
        precondition(cancelled.status == "cancelled" && cancelled.destination == nil)
        await bridge.shutdown()
        for (url, original) in zip(sources, originals) {
            let current = try Data(contentsOf: url)
            precondition(current == original)
        }
        let records = try files.contentsOfDirectory(atPath: journal.path)
        let paths = try files.contentsOfDirectory(at: output, includingPropertiesForKeys: nil).map(\.path)
        precondition(records.isEmpty && Set(paths) == published)
        print("PASS video planning, mixed jobs, cancellation, unchanged inputs and cleanup")
    }

    // Both clips use the same coded dimensions, regardless of display rotation.
    // Probe independently so a missing helper or failed encode cannot skip a test.
    private static func supportsH264(hardware: Bool) -> Bool {
        let mode = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: hardware,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: hardware
        ] as CFDictionary
        var id: CFString?
        let status = VTCopySupportedPropertyDictionaryForEncoder(
            width: 320, height: 180, codecType: kCMVideoCodecType_H264,
            encoderSpecification: mode, encoderIDOut: &id, supportedPropertiesOut: nil
        )
        return status == noErr && id != nil
    }

    private static func submit(_ source: URL, _ options: VideoOptions, _ bridge: JobBridge,
                               cancel: Bool = false) async throws -> DesktopItem {
        let submission = await bridge.submit([source.path], dropped: false, options: ImageOptions().forVideo(options))
        guard let id = submission.jobId else { preconditionFailure("Video submission: \(submission)") }
        if cancel {
            let deadline = ContinuousClock.now + .seconds(5)
            while await bridge.snapshot(id).first?.phase == "queued" {
                precondition(ContinuousClock.now < deadline, "Video did not start")
                try await Task.sleep(for: .milliseconds(1))
            }
            await bridge.cancel(id)
            await bridge.cancel(id)
        }
        let item = try await BatchRunnerTests.terminal(bridge, id)
        await bridge.forget(id)
        return item
    }
}
