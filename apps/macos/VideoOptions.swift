import SwiftUI

enum VideoContainer: String, Codable { case mp4 = "MP4", mov = "MOV" }
enum VideoCodec: String, Codable { case h264 = "H.264", hevc = "HEVC" }
enum VideoAudio: String, Codable { case keep, aac, remove }
enum VideoAcceleration: String, Codable { case auto, hardware, software }

struct VideoOptions: Equatable, Codable, Sendable {
    var container = VideoContainer.mp4
    var codec = VideoCodec.h264
    var quality = 75.0
    var fit: FitOptions?
    var bitrate: UInt32?
    var longEdge: UInt32?
    var fps: UInt32?
    var audio = VideoAudio.keep
    var acceleration = VideoAcceleration.auto
    var optimize = false
    var directory: URL?
    var temporary = false
    var nameTemplate = ""

    init() {}

    static func matches(_ path: String) -> Bool {
        ["mp4", "mov", "m4v"].contains((path as NSString).pathExtension.lowercased())
    }

    var title: String { "\(container.rawValue) · \(codec.rawValue)" }
    var shortSummary: String {
        let rate = bitrate.map { "\($0 / 1000)k" } ?? "Q\(Int(quality))"
        let size = longEdge.map { " · \($0)px" } ?? ""
        let cap = fps.map { " · \($0)fps" } ?? ""
        let sound = switch audio { case .keep: ""; case .aac: " · AAC"; case .remove: " · Muted" }
        return title + " · " + rate + size + cap + sound + (fit.map { " · ≤ " + $0.label } ?? "")
    }

    var summary: String {
        let rate = bitrate.map { "\($0 / 1000) kbps" } ?? "Quality \(Int(quality))"
        let size = longEdge.map { "Up to \($0) px" } ?? "Original size"
        let sound = switch audio { case .keep: "Keep audio"; case .aac: "AAC"; case .remove: "Muted" }
        let cap = fps.map { " · \($0) fps" } ?? ""
        return "\(size) · \(rate)\(cap) · \(sound)" + (fit.map { " · ≤ " + $0.label } ?? "")
    }

    var validation: String? {
        if let issue = fit?.validation { return issue }
        guard (1...100).contains(quality), (64_000...200_000_000).contains(bitrate ?? 64_000),
              (16...4096).contains(longEdge ?? 4096), (1...240).contains(fps ?? 240)
        else { return "Check video quality, bitrate, size and frame rate." }
        if let directory, temporary || !directory.isFileURL || !["", "localhost"].contains(directory.host ?? "")
            || !directory.path.hasPrefix("/") || directory.path.contains("\0") {
            return "Choose a local folder."
        }
        if !nameTemplate.isEmpty && outputNamePreview(source: "clip.mov", outputDirectory: nil,
                nameTemplate: nameTemplate, format: .mp4, width: 1920, height: 1080) == nil {
            return "Use a relative filename ending in .{ext}."
        }
        return nil
    }

    var storedChoices: Data? { try? PropertyListEncoder().encode(self) }
    init?(storedChoices: Data) {
        guard let value = try? PropertyListDecoder().decode(Self.self, from: storedChoices),
              value.validation == nil else { return nil }
        self = value
    }

    var request: VideoExport {
        let mode: AudioMode = switch audio { case .keep: .keep; case .aac: .aac; case .remove: .remove }
        let device: Acceleration = switch acceleration {
        case .auto: .auto
        case .hardware: .hardware
        case .software: .software
        }
        return VideoExport(container: container == .mp4 ? .mp4 : .mov,
                           codec: codec == .h264 ? .h264 : .hevc,
                           quality: UInt8(min(100, max(1, quality.rounded()))),
                           bitrate: bitrate, longEdge: longEdge, fps: fps,
                           audio: mode, acceleration: device, optimize: optimize, fit: fit?.request)
    }
}

/// Shared by Settings, the per-result editor and each Batch scope.
struct VideoControls: View {
    @Binding var settings: VideoOptions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Container")
                    Picker("Container", selection: $settings.container) {
                        Text("MP4").tag(VideoContainer.mp4)
                        Text("MOV").tag(VideoContainer.mov)
                    }.labelsHidden().pickerStyle(.segmented)
                }
                GridRow {
                    Text("Codec")
                    Picker("Codec", selection: $settings.codec) {
                        Text("H.264").tag(VideoCodec.h264)
                        Text("HEVC").tag(VideoCodec.hevc)
                    }.labelsHidden().pickerStyle(.segmented)
                }
                GridRow {
                    Picker("Rate control", selection: Binding(
                        get: { settings.bitrate != nil },
                        set: { settings.bitrate = $0 ? 4_000_000 : nil }
                    )) {
                        Text("Quality").tag(false)
                        Text("Bitrate").tag(true)
                    }.labelsHidden().fixedSize()
                    if settings.bitrate != nil {
                        Picker("Bitrate", selection: $settings.bitrate) {
                            ForEach([500, 1000, 2000, 4000, 8000, 12000, 20000, 50000], id: \.self) { rate in
                                Text("\(rate) kbps").tag(UInt32?(UInt32(rate * 1000)))
                            }
                        }.labelsHidden()
                    } else {
                        HStack {
                            Slider(value: $settings.quality, in: 1...100, step: 1)
                                .accessibilityLabel("Video quality")
                            Text("\(Int(settings.quality))").monospacedDigit().frame(width: 28)
                        }
                    }
                }
                GridRow {
                    Text("Long edge")
                    Picker("Long edge", selection: $settings.longEdge) {
                        Text("Original size").tag(UInt32?.none)
                        ForEach([640, 960, 1280, 1920, 2560, 3840], id: \.self) { side in
                            Text("Up to \(side) px").tag(UInt32?(UInt32(side)))
                        }
                    }.labelsHidden()
                }
                GridRow {
                    Text("Frame rate")
                    Picker("Frame rate", selection: $settings.fps) {
                        Text("Keep timing").tag(UInt32?.none)
                        ForEach([15, 24, 25, 30, 50, 60], id: \.self) { rate in
                            Text("Cap at \(rate) fps").tag(UInt32?(UInt32(rate)))
                        }
                    }.labelsHidden().help("Drop frames above the cap without changing playback speed.")
                }
                GridRow {
                    Text("Audio")
                    Picker("Audio", selection: $settings.audio) {
                        Text("Keep AAC").tag(VideoAudio.keep)
                        Text("Convert to AAC").tag(VideoAudio.aac)
                        Text("Remove audio").tag(VideoAudio.remove)
                    }.labelsHidden()
                }
                GridRow {
                    Text("Encoder")
                    Picker("Encoder", selection: $settings.acceleration) {
                        Text("Auto").tag(VideoAcceleration.auto)
                        Text("Hardware").tag(VideoAcceleration.hardware)
                        Text("Software").tag(VideoAcceleration.software)
                    }.labelsHidden()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            FitControls(fit: $settings.fit, initial: .mb10)
            Toggle("Skip larger results", isOn: $settings.optimize)
            Text("Auto tries hardware first, then software. Plims checks encoder availability on your Mac for each clip.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Text("Save to")
                Picker("Save to", selection: Binding<OutputPolicy>(
                    get: { settings.temporary ? .temporary : (settings.directory == nil ? .sibling : .folder) },
                    set: { policy in
                        if policy == .folder { chooseFolder() }
                        else { settings.directory = nil; settings.temporary = policy == .temporary }
                    }
                )) {
                    Text("Beside originals").tag(OutputPolicy.sibling)
                    Text("Choose folder…").tag(OutputPolicy.folder)
                    Text("Temporary folder").tag(OutputPolicy.temporary)
                }.labelsHidden()
            }
            if let directory = settings.directory {
                Button(directory.path, action: chooseFolder).buttonStyle(.link)
                    .lineLimit(1).truncationMode(.middle).help(directory.path)
            }
            TextField("File name", text: $settings.nameTemplate, prompt: Text("{name}.plims.{ext}"))
                .autocorrectionDisabled().textFieldStyle(.roundedBorder)
            Text("Use {name}, {width}, {height}, {year} or {month}. End with .{ext}.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let issue = settings.validation {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        .font(.system(size: 12))
    }

    private func chooseFolder() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.resolvesAliases = false
        picker.directoryURL = settings.directory
        picker.prompt = "Select Folder"
        if picker.runModal() == .OK, let url = picker.url, url.isFileURL {
            settings.temporary = false
            settings.directory = url
        }
    }
}

extension VideoOptions {
    func forDrop(strong: Bool) -> Self {
        guard strong else { return self }
        var copy = self
        if let bitrate {
            copy.bitrate = max(64_000, bitrate * 3 / 4)
        } else {
            copy.quality = min(quality, 55)
        }
        return copy
    }
}

extension DesktopVideoResult {
    var details: String {
        func describe(_ info: VideoInfo) -> String {
            let time = (Double(info.durationMs) / 1000).formatted(.number.precision(.fractionLength(0...2)))
            let fps = info.fps.formatted(.number.precision(.fractionLength(0...2)))
            let rate = info.variable ? "VFR" : "\(fps) fps"
            let sound = info.audio?.uppercased() ?? "Silent"
            let codec = info.codec == "h264" ? "H.264" : info.codec.uppercased()
            return "\(codec) · \(info.width)×\(info.height) · \(time) s · \(rate) · \(sound)"
        }
        var text = "Original  " + describe(input)
        if let output { text += "\nExport  " + describe(output) }
        if let encoder { text += "\n" + encoder }
        return text
    }
}
