import SwiftUI

/// Each override is a complete export for its media type. Editing a broader scope leaves
/// deliberate choices on individual rows intact.
struct BatchConfiguration: Equatable {
    var defaults: ImageOptions
    var images: ImageOptions?
    var videoDefaults = VideoOptions()
    var videos: VideoOptions?
    var preserveFolders = false

    func effective(for override: ImageOptions? = nil) -> ImageOptions {
        override ?? images ?? defaults
    }

    func effectiveVideo(for override: VideoOptions? = nil) -> VideoOptions {
        override ?? videos ?? videoDefaults
    }
}

struct BatchPreset: Identifiable, Equatable {
    enum Scope: String, CaseIterable {
        case batch = "Whole batch", images = "Images", videos = "Videos"

        var symbol: String {
            switch self {
            case .batch: "square.stack"
            case .images: "photo"
            case .videos: "film"
            }
        }
    }

    let id: UUID
    let name: String
    let configuration: BatchConfiguration
    let scope: Scope

    init(id: UUID = UUID(), name: String, configuration: BatchConfiguration, scope: Scope = .batch) {
        self.id = id
        self.name = name
        self.scope = scope
        self.configuration = switch scope {
        case .batch: configuration
        case .images: BatchConfiguration(defaults: configuration.effective())
        case .videos: BatchConfiguration(defaults: ImageOptions(), videoDefaults: configuration.effectiveVideo())
        }
    }

    init(name: String, configuration: BatchConfiguration, imagesOnly: Bool) {
        self.init(name: name, configuration: configuration, scope: imagesOnly ? .images : .batch)
    }

    var description: String {
        switch scope {
        case .batch: configuration.effective().title + " · " + configuration.effectiveVideo().title
        case .images: configuration.effective().title
        case .videos: configuration.effectiveVideo().title
        }
    }

    func applying(to current: BatchConfiguration) -> BatchConfiguration {
        var result = current
        switch scope {
        case .batch: return configuration
        case .images: result.images = configuration.effective()
        case .videos: result.videos = configuration.effectiveVideo()
        }
        return result
    }
}

struct BatchOptionsView: View {
    private enum Scope { case batch, images, videos, selection }
    private typealias ViewState<Value> = SwiftUI.State<Value>

    @ObservedObject var preferences: Preferences
    @Binding var configuration: BatchConfiguration
    @Binding var selection: ImageOptions?
    @Binding var videoSelection: VideoOptions?
    let selected: (images: Int, videos: Int)
    private var selectedCount: Int { selected.images + selected.videos }
    @ViewState private var scope = Scope.batch
    @ViewState private var saving = false
    @ViewState private var presetName = ""
    @ViewState private var saveScope = BatchPreset.Scope.batch

    private var options: Binding<ImageOptions> {
        switch scope {
        case .batch: $configuration.defaults
        case .images, .videos: Binding(get: { configuration.effective() }, set: { configuration.images = $0 })
        case .selection: Binding(get: { configuration.effective(for: selection) }, set: { selection = $0 })
        }
    }

    private var videoOptions: Binding<VideoOptions> {
        switch scope {
        case .batch: $configuration.videoDefaults
        case .images, .videos: Binding(get: { configuration.effectiveVideo() }, set: { configuration.videos = $0 })
        case .selection: Binding(get: { configuration.effectiveVideo(for: videoSelection) }, set: { videoSelection = $0 })
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 12) {
                HStack {
                    Text("Export settings").font(.headline)
                    Spacer()
                    presets
                }
                Picker("Apply to", selection: $scope) {
                    Text("Batch").tag(Scope.batch)
                    Text("Images").tag(Scope.images)
                    Text("Videos").tag(Scope.videos)
                    Text("Selected").tag(Scope.selection).disabled(selectedCount == 0)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
            }
            .padding(14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    scopeNote
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if scope == .batch {
                        Toggle("Keep subfolders in the output folder", isOn: $configuration.preserveFolders)
                    }
                    if scope == .batch || scope == .images || (scope == .selection && selected.images > 0) {
                        if scope == .batch { Text("Image defaults").font(.headline) }
                        if scope == .selection { Text("Images (\(selected.images))").font(.headline) }
                        imageControls
                    }
                    if scope == .batch || scope == .videos || (scope == .selection && selected.videos > 0) {
                        if scope == .batch || (scope == .selection && selected.images > 0) { Divider() }
                        if scope == .batch { Text("Video defaults").font(.headline) }
                        if scope == .selection { Text("Videos (\(selected.videos))").font(.headline) }
                        VideoControls(settings: videoOptions)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(scope)
        }
        .onChange(of: selectedCount) {
            if selectedCount == 0 && scope == .selection { scope = .batch }
        }
        .sheet(isPresented: $saving) { saveSheet }
    }

    @ViewBuilder private var imageControls: some View {
        ExportControls(settings: options, chooseFolder: chooseFolder)
        VStack(alignment: .leading, spacing: 6) {
            Text("File name").font(.subheadline.weight(.medium))
            TextField("File name template", text: options.nameTemplate, prompt: Text("{name}.plims.{ext}"))
                .labelsHidden()
                .autocorrectionDisabled()
            Text("Use {name}, {width}, {height}, {year} or {month}. End with .{ext}.")
                .font(.caption).foregroundStyle(.secondary)
            if let issue = options.wrappedValue.validation {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private var scopeNote: some View {
        switch scope {
        case .batch:
            Text("Defaults apply to files without overrides.")
            if configuration.images != nil { Button("Edit image overrides") { scope = .images }.buttonStyle(.link) }
            if configuration.videos != nil { Button("Edit video overrides") { scope = .videos }.buttonStyle(.link) }
        case .images:
            if configuration.images != nil {
                Button("Use batch defaults") { configuration.images = nil }.buttonStyle(.link)
            } else {
                Text("Uses batch defaults until you edit an image setting.")
            }
        case .videos:
            if configuration.videos != nil {
                Button("Use batch defaults") { configuration.videos = nil }.buttonStyle(.link)
            } else {
                Text("Uses batch defaults until you edit a video setting.")
            }
        case .selection:
            if selectedCount > 1 {
                Text("Showing the first file of each type. Edits apply to selected files of the same type.")
            }
            if selection != nil || videoSelection != nil || selectedCount > 1 {
                Button("Clear selected overrides") {
                    if selected.images > 0 { selection = nil }
                    if selected.videos > 0 { videoSelection = nil }
                }.buttonStyle(.link)
            } else {
                Text("Edits apply only to this file.")
            }
        }
    }

    private var presets: some View {
        Menu("Presets") {
            Button("Save Preset…") {
                presetName = ""
                saveScope = switch scope {
                case .batch: .batch
                case .images: .images
                case .videos: .videos
                case .selection: selected.images == 0 ? .videos : (selected.videos == 0 ? .images : .batch)
                }
                saving = true
            }
            if let recent = preferences.recentBatch {
                Button("Restore Last Settings") {
                    configuration = recent
                    scope = .batch
                }
            }
            if !preferences.batchPresets.isEmpty {
                Divider()
                ForEach(preferences.batchPresets) { preset in
                    Button {
                        configuration = preset.applying(to: configuration)
                        scope = switch preset.scope {
                        case .batch: .batch
                        case .images: .images
                        case .videos: .videos
                        }
                    } label: {
                        Label(preset.name, systemImage: preset.scope.symbol)
                    }
                }
            }
        }
        .fixedSize()
    }

    private var saveSheet: some View {
        let name = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
        let duplicate = preferences.batchPresets.contains { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
        let value = presetConfiguration
        let issue = switch saveScope {
        case .batch: value.effective().validation ?? value.defaults.validation ??
            value.effectiveVideo().validation ?? value.videoDefaults.validation
        case .images: value.effective().validation
        case .videos: value.effectiveVideo().validation
        }
        return VStack(alignment: .leading, spacing: 14) {
            Text("Save preset").font(.headline)
            TextField("Preset name", text: $presetName)
            Picker("Save", selection: $saveScope) {
                ForEach(BatchPreset.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            Text(presetNote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let issue {
                Text(issue).foregroundStyle(.orange)
            } else if duplicate {
                Text("A preset already uses this name.").foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel") { saving = false }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    preferences.batchPresets.append(BatchPreset(name: name, configuration: value, scope: saveScope))
                    saving = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty || duplicate || issue != nil)
            }
        }
        .frame(width: 320)
        .padding(20)
    }

    private var presetConfiguration: BatchConfiguration {
        var result = configuration
        if scope == .selection {
            if saveScope == .images { result.images = selection ?? configuration.images }
            if saveScope == .videos { result.videos = videoSelection ?? configuration.videos }
        }
        return result
    }

    private var presetNote: String {
        switch saveScope {
        case .batch: "Save image and video settings and folder layout. Individual file overrides stay with this batch."
        case .images: scope == .selection && selected.images > 0
            ? "Use the first selected image’s settings." : "Apply image settings without changing video settings."
        case .videos: scope == .selection && selected.videos > 0
            ? "Use the first selected video’s settings." : "Apply video settings without changing image settings."
        }
    }

    private func chooseFolder() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.resolvesAliases = false
        picker.directoryURL = options.wrappedValue.directory
        picker.prompt = "Select Folder"
        guard picker.runModal() == .OK, let url = picker.url, url.isFileURL else { return }
        var updated = options.wrappedValue
        updated.temporary = false
        updated.directory = url
        options.wrappedValue = updated
    }
}
