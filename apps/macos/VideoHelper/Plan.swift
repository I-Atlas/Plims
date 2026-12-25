import AVFoundation
import VideoToolbox

struct Plan {
    struct Encoder {
        let hardware: Bool
        let identifier: String
        var name: String { hardware ? "VideoToolbox · Hardware" : "VideoToolbox · Software" }

        var specification: [String: Any] {
            [
                kVTVideoEncoderSpecification_EncoderID as String: identifier,
                kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: hardware,
                kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: hardware
            ]
        }
    }

    let movie: Movie
    let options: Request.Options
    let width, height: Int
    var swapped: Bool { movie.info.rotation == 90 || movie.info.rotation == 270 }
    var codedWidth: Int { swapped ? height : width }
    var codedHeight: Int { swapped ? width : height }
    var audio: Movie.Audio? { options.audio == .remove ? nil : movie.audio }
    var fileType: AVFileType { options.container == .mp4 ? .mp4 : .mov }

    init(movie: Movie, options: Request.Options) throws {
        guard !movie.info.hdr else { throw Failure.hdr }
        if let source = movie.audio {
            switch options.audio {
            case .keep where source.codec != "aac": throw Failure.audio
            case .aac where source.channels > 2: throw Failure.audio
            default: break
            }
        }
        let info = movie.info
        let edge = max(info.width, info.height)
        let target = min(edge, Int(options.longEdge ?? 4096))
        // Chroma subsampling requires even dimensions. Round down at the
        // requested boundary and never enlarge a source.
        let width = info.width * target / edge / 2 * 2
        let height = info.height * target / edge / 2 * 2
        guard min(width, height) >= 16 else { throw Failure.limit }
        self.width = width
        self.height = height
        self.movie = movie
        self.options = options
    }

    /// Probe the actual requested geometry. Pin the selected encoder ID when
    /// writing, so a forced choice cannot silently select a different backend.
    func encoders(lookup: (Bool) -> String?) -> [Encoder] {
        let modes: [Bool]
        switch options.acceleration {
        case .hardware: modes = [true]
        case .software: modes = [false]
        case .auto: modes = [true, false]
        }
        return modes.compactMap { hardware in
            lookup(hardware).map { Encoder(hardware: hardware, identifier: $0) }
        }
    }

    func probe(hardware: Bool) -> String? {
        let type = options.codec == .h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC
        var id: CFString?
        let spec = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: hardware,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: hardware
        ] as CFDictionary
        let status = VTCopySupportedPropertyDictionaryForEncoder(
            width: Int32(codedWidth), height: Int32(codedHeight), codecType: type,
            encoderSpecification: spec, encoderIDOut: &id, supportedPropertiesOut: nil
        )
        guard status == noErr, let id else { return nil }
        return id as String
    }

    var bitrate: UInt32 {
        if let rate = options.bitrate { return rate }
        // AVVideoQualityKey does not apply to AVC/HEVC. Map the quality
        // control to bits per pixel per frame, unless a bitrate was requested.
        let fps = min(movie.info.fps > 0 ? movie.info.fps : 30, Double(options.fps ?? 240))
        let bits = Double(width * height) * fps * (0.015 + 0.18 * pow(Double(options.quality) / 100, 2))
        let estimate = min(200_000_000, max(64_000, bits * (options.codec == .hevc ? 0.7 : 1)))
        return UInt32(estimate)
    }

    func videoSettings(_ encoder: Encoder) -> [String: Any] {
        var settings: [String: Any] = [
            AVVideoCodecKey: options.codec == .h264 ? AVVideoCodecType.h264 : AVVideoCodecType.hevc,
            AVVideoWidthKey: codedWidth, AVVideoHeightKey: codedHeight,
            AVVideoScalingModeKey: AVVideoScalingModeResize,
            AVVideoEncoderSpecificationKey: encoder.specification,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(bitrate),
                AVVideoAllowFrameReorderingKey: false
            ] as [String: Any]
        ]
        if movie.colorTags.count == 3 { settings[AVVideoColorPropertiesKey] = movie.colorTags }
        return settings
    }

    /// Reserve encoded audio and a small allowance for the movie index.
    /// A rate estimate only selects the first pass. The closed file decides.
    func fitting(_ limit: Request.Limit) async throws -> Plan {
        var audioBytes = 0.0
        if let audio {
            if options.audio == .keep {
                let bytes = try await audio.track.load(.totalSampleDataLength)
                audioBytes = Double(max(0, bytes))
            } else {
                audioBytes = Double(audio.channels) * 96_000 * audio.range.duration.seconds / 8
            }
        }
        let payload = Double(limit.bytes) * 0.98 - 4096 - audioBytes
        let rate = max(64_000, min(Double(bitrate), payload * 8 / movie.range.duration.seconds))
        var next = options
        next.bitrate = UInt32(rate)
        return try Plan(movie: movie, options: next)
    }

    /// VideoToolbox targets an average. Use the measured overshoot to lower
    /// the next request, trying the rate floor before any permitted resize.
    func retry(_ limit: Request.Limit, measured: UInt64, pass: Int) throws -> Plan {
        guard measured > limit.bytes else { throw Failure.invalidOptions }
        var next = options
        if bitrate > 64_000 {
            let factor = 0.90 * Double(limit.bytes) / Double(measured)
            next.bitrate = pass >= 2 ? 64_000 : max(64_000, UInt32(Double(bitrate) * factor))
        } else {
            guard limit.allowResize else { throw Failure.unreachable }
            let edge = max(width, height)
            // Plan derives both even dimensions from the original aspect ratio.
            let short = min(movie.info.width, movie.info.height)
            let minimum = (16 * max(movie.info.width, movie.info.height) + short - 1) / short
            let smaller = max(minimum, edge * 2 / 3)
            guard smaller < edge else { throw Failure.unreachable }
            next.longEdge = UInt32(smaller)
        }
        return try Plan(movie: movie, options: next)
    }

    var outputTransform: CGAffineTransform {
        var transform = movie.transform
        transform.tx = 0
        transform.ty = 0
        let bounds = CGRect(x: 0, y: 0, width: codedWidth, height: codedHeight).applying(transform)
        transform.tx = -bounds.minX
        transform.ty = -bounds.minY
        return transform
    }
}
