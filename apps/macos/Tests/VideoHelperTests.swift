import AVFoundation

/// Keep request validation, metadata, fallback order and timestamp checks
/// available on hosts where the system encoder service cannot be contacted.
@main
struct VideoHelperTests {
    static func main() async throws {
        let fixtures = URL(fileURLWithPath: "specs/fixtures/video", isDirectory: true)
        let rotated = try await Movie(url: fixtures.appendingPathComponent("rotated.mov"))
        let silent = try await Movie(url: fixtures.appendingPathComponent("silent.mp4"))
        let hdr = try await Movie(url: fixtures.appendingPathComponent("hdr.mov"))
        precondition(rotated.info.rotation == 90 && rotated.info.variable && rotated.info.audio == "aac")
        precondition(!silent.info.variable && silent.info.audio == nil)
        precondition(hdr.info.hdr && hdr.info.codec == "hevc")
        do {
            _ = try Plan(movie: hdr, options: options())
            preconditionFailure("An SDR conversion of HDR input needs explicit permission")
        } catch Failure.hdr {}

        let sized = try Plan(movie: rotated, options: options(edge: 201))
        precondition(sized.width == 112 && sized.height == 200)
        precondition(sized.codedWidth == 200 && sized.codedHeight == 112)
        let display = CGRect(x: 0, y: 0, width: sized.codedWidth, height: sized.codedHeight)
            .applying(sized.outputTransform)
        precondition(display == CGRect(x: 0, y: 0, width: 112, height: 200))
        let original = try Plan(movie: silent, options: options(edge: 3840))
        precondition(original.width == 320 && original.height == 180)
        try testEncoderChoices(silent)
        try testTiming(silent, rotated: rotated)
        try await testFit(rotated)
        print("PASS native video probe, dimensions, HDR refusal, encoder order, frame timing and size search")
    }

    private static func options(
        acceleration: Request.Options.Acceleration = .auto, edge: UInt32? = nil, fps: UInt32? = nil
    ) -> Request.Options {
        Request.Options(container: .mp4, codec: .h264, quality: 75, bitrate: nil, longEdge: edge,
                        fps: fps, audio: .keep, acceleration: acceleration)
    }

    private static func testEncoderChoices(_ movie: Movie) throws {
        let auto = try Plan(movie: movie, options: options())
        let hardware = try Plan(movie: movie, options: options(acceleration: .hardware))
        let software = try Plan(movie: movie, options: options(acceleration: .software))
        func both(_ hardware: Bool) -> String? { hardware ? "chip" : "cpu" }
        precondition(auto.encoders(lookup: both).map(\.identifier) == ["chip", "cpu"])
        precondition(auto.encoders { $0 ? nil : "cpu" }.map(\.identifier) == ["cpu"])
        precondition(auto.encoders { _ in nil }.isEmpty)
        precondition(hardware.encoders { $0 ? nil : "cpu" }.isEmpty)
        precondition(software.encoders { $0 ? "chip" : nil }.isEmpty)
        precondition(hardware.encoders(lookup: both).map(\.identifier) == ["chip"])
        precondition(software.encoders(lookup: both).map(\.identifier) == ["cpu"])
    }

    private static func testFit(_ movie: Movie) async throws {
        let fixed = Request.Limit(bytes: 100_000, allowResize: false)
        func first(_ audio: Request.Options.Audio) async throws -> Plan {
            let settings = Request.Options(container: .mp4, codec: .h264, quality: 75, bitrate: 2_000_000,
                                           longEdge: nil, fps: 15, audio: audio, acceleration: .auto, fit: fixed)
            return try await Plan(movie: movie, options: settings).fitting(fixed)
        }
        let muted = try await first(.remove)
        let kept = try await first(.keep)
        let converted = try await first(.aac)
        precondition(muted.bitrate < 400_000, "Reserve space for headers and sample tables")
        precondition(kept.bitrate < muted.bitrate && converted.bitrate < muted.bitrate)
        let lower = try kept.retry(fixed, measured: 120_000, pass: 1)
        let floor = try lower.retry(fixed, measured: 105_000, pass: 2)
        precondition(lower.bitrate < kept.bitrate && floor.bitrate == 64_000)
        precondition(floor.width == 180 && floor.height == 320)
        do {
            _ = try floor.retry(fixed, measured: 100_001, pass: 3)
            preconditionFailure("An exhausted rate search must preserve fixed dimensions")
        } catch Failure.unreachable {}
        let flexible = Request.Limit(bytes: fixed.bytes, allowResize: true)
        let resized = try floor.retry(flexible, measured: 100_001, pass: 3)
        precondition(resized.width == 118 && resized.height == 212)
        precondition(resized.movie.asset === movie.asset && resized.audio != nil && resized.options.fps == 15)
        let generous = Request.Limit(bytes: 10_000_000, allowResize: false)
        let original = try Plan(movie: movie, options: options())
        let unchanged = try await original.fitting(generous)
        precondition(unchanged.bitrate == original.bitrate)

        let folder = URL(fileURLWithPath: "target", isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("impossible.mp4")
        var impossible = options()
        impossible.fit = Request.Limit(bytes: 1, allowResize: true)
        let request = Request(source: movie.asset.url.path, output: output.path, options: impossible, attempts: 6)
        do {
            _ = try await request.process()
            preconditionFailure("The smallest container cannot fit into one byte")
        } catch Failure.unreachable {}
        precondition(!FileManager.default.fileExists(atPath: output.path))

        // Simulate each completed mux without requiring VideoToolbox. This
        // exercises the real retry loop and handling of the private movie.
        var limited = kept.options
        limited.fit = flexible
        let bounded = Request(source: movie.asset.url.path, output: output.path, options: limited, attempts: 4)
        var passes: [Plan] = []
        do {
            _ = try await bounded.process { plan, url in
                precondition(plan.movie.asset.url.path == movie.asset.url.path && plan.audio != nil)
                passes.append(plan)
                try Data(count: Int(flexible.bytes) + 1).write(to: url, options: .withoutOverwriting)
                return (60, Plan.Encoder(hardware: false, identifier: "fixture"))
            }
            preconditionFailure("An oversize movie must never reach verification")
        } catch Failure.unreachable {}
        precondition(passes.map(\.height) == [320, 320, 320, 212])
        precondition(!FileManager.default.fileExists(atPath: output.path))
    }

    private static func testTiming(_ silent: Movie, rotated: Movie) throws {
        func timestamps(_ movie: Movie, _ rate: UInt32?) throws -> [CMTime] {
            var timeline = SourceTimeline(try Plan(movie: movie, options: options(fps: rate)))
            var result: [CMTime] = []
            while let next = timeline.next() { result.append(next) }
            return result
        }
        let original = try timestamps(rotated, nil)
        let highCap = try timestamps(rotated, 60)
        let lowCap = try timestamps(rotated, 15)
        precondition(original.count == 60 && highCap == original)
        precondition(lowCap.count == 30 && lowCap.allSatisfy(original.contains))
        precondition(lowCap.first == .zero && lowCap.last! > CMTime(value: 19, timescale: 10))
        precondition(rotated.audio?.range.end == rotated.range.end)
        let capped = try timestamps(silent, 24)
        precondition(capped.count == 48 && capped.last! > CMTime(value: 19, timescale: 10))

        var schedule = FrameSchedule(rate: 30, range: CMTimeRange(
            start: CMTime(value: 1, timescale: 2), duration: CMTime(value: 1001, timescale: 10)
        ))
        let count = (0..<6000).filter { index in
            let time = CMTime(value: 30_000 + Int64(index) * 1001, timescale: 60_000)
            return schedule.accepts(time)
        }.count
        precondition(count == 3003, "59.94 fps must not accumulate drift at 30 fps")
    }
}
