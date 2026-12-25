import Foundation

/// One request per helper. Only the parent owns cancellation and publication.
/// Stdout carries typed reports and excludes paths and framework diagnostics.
struct Request: Decodable {
    let source: String
    let output: String?
    let options: Options
    let attempts: UInt8

    struct Limit: Decodable {
        let bytes: UInt64
        let allowResize: Bool
    }

    struct Options: Decodable {
        enum Container: String, Decodable { case mp4, mov }
        enum Codec: String, Decodable { case h264, hevc }
        enum Audio: String, Decodable { case keep, aac, remove }
        enum Acceleration: String, Decodable { case auto, hardware, software }

        let container: Container
        let codec: Codec
        let quality: UInt8
        var bitrate: UInt32?
        var longEdge: UInt32?
        let fps: UInt32?
        let audio: Audio
        let acceleration: Acceleration
        var fit: Limit? = nil

        func validate() throws {
            guard (1...100).contains(quality),
                  fit?.bytes != 0,
                  (64_000...200_000_000).contains(bitrate ?? 64_000),
                  (16...4096).contains(longEdge ?? 4096),
                  (1...240).contains(fps ?? 240) else { throw Failure.invalidOptions }
        }
    }

    struct Result: Encodable {
        let input: VideoInfo
        let width, height: Int
        let encoder: String?
        let output: VideoInfo?
    }

    func process() async throws -> Result {
        try await process(encodePass: encode)
    }

    func process(encodePass: (Plan, URL) async throws -> (Int, Plan.Encoder)) async throws -> Result {
        try options.validate()
        guard source.hasPrefix("/"), !source.utf8.contains(0) else { throw Failure.unsupported }
        let movie: Movie
        do {
            movie = try await Movie(url: URL(fileURLWithPath: source))
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.corrupt
        }
        var plan = try Plan(movie: movie, options: options)
        guard let output else {
            let encoders = plan.encoders(lookup: plan.probe)
            return Result(input: movie.info, width: plan.width, height: plan.height,
                          encoder: encoders.first?.name, output: nil)
        }
        let target = URL(fileURLWithPath: output)
        guard output.hasPrefix("/"), !output.utf8.contains(0),
              target.pathExtension == options.container.rawValue,
              !FileManager.default.fileExists(atPath: output) else { throw Failure.write }
        guard (1...6).contains(attempts) else { throw Failure.invalidOptions }
        if let limit = options.fit {
            // Even the required container signature cannot fit.
            guard limit.bytes >= 12 else { throw Failure.unreachable }
            plan = try await plan.fitting(limit)
        }
        for pass in 1...Int(attempts) {
            let (frameCount, encoder) = try await encodePass(plan, target)
            if let limit = options.fit {
                // Read fresh attributes, since each pass reuses the same URL.
                let attributes = try FileManager.default.attributesOfItem(atPath: target.path)
                guard let length = (attributes[.size] as? NSNumber)?.uint64Value, length > 0 else {
                    throw Failure.verification
                }
                if length > limit.bytes {
                    do { try FileManager.default.removeItem(at: target) }
                    catch { throw Failure.write }
                    guard pass < attempts else { throw Failure.unreachable }
                    plan = try plan.retry(limit, measured: length, pass: pass)
                    continue
                }
            }
            emit(["verifying": true])
            do {
                let candidate = try await Movie(url: target)
                try plan.verify(candidate, frames: frameCount)
                return Result(input: movie.info, width: plan.width, height: plan.height,
                              encoder: encoder.name, output: candidate.info)
            } catch {
                throw Failure.verification
            }
        }
        throw Failure.unreachable
    }

    private func encode(_ plan: Plan, to target: URL) async throws -> (Int, Plan.Encoder) {
        let encoders = plan.encoders(lookup: plan.probe)
        guard !encoders.isEmpty else {
            switch options.acceleration {
            case .hardware: throw Failure.hardwareUnavailable
            case .software: throw Failure.softwareUnavailable
            case .auto: throw Failure.encoderUnavailable
            }
        }
        for encoder in encoders {
            do {
                return (try await plan.encode(to: target, using: encoder), encoder)
            } catch Failure.encode where encoder.hardware && encoders.count > 1 {
                // Retry a failed hardware session from the untouched source.
                // The target is a new file in the parent's private work directory.
                if FileManager.default.fileExists(atPath: target.path) {
                    do { try FileManager.default.removeItem(at: target) }
                    catch { throw Failure.write }
                }
                continue
            }
        }
        throw Failure.encode
    }
}

enum Failure: String, Error {
    case unsupported = "unsupported_media"
    case corrupt = "corrupt_media"
    case streams = "unsupported_streams"
    case hdr = "hdr_unsupported"
    case audio = "incompatible_audio"
    case invalidOptions = "invalid_video_options"
    case unreachable = "target_unreachable"
    case limit = "video_limit"
    case hardwareUnavailable = "hardware_unavailable"
    case softwareUnavailable = "software_unavailable"
    case encoderUnavailable = "encoder_unavailable"
    case encode = "encode_failed"
    case verification = "verification_failed"
    case write = "write_failed"
    case full = "storage_full"
}

func emit(_ message: some Encodable) {
    guard var data = try? JSONEncoder().encode(message) else { return }
    data.append(10)
    FileHandle.standardOutput.write(data)
}

#if !PLIMS_VIDEO_TESTS
@main
enum VideoHelper {
    static func main() async {
        do {
            guard let line = readLine(), line.utf8.count <= 16_384,
                  let request = try? JSONDecoder().decode(Request.self, from: Data(line.utf8))
            else { throw Failure.invalidOptions }
            emit(try await request.process())
        } catch let failure as Failure {
            emit(["error": failure.rawValue])
        } catch {
            emit(["error": Failure.encode.rawValue])
        }
    }
}
#endif
