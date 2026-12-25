import SwiftUI

struct ExcludedApps: View {
    @Binding var ids: Set<String>
    let error: String?
    let choose: () -> Void

    var body: some View {
        ForEach(ids.sorted(), id: \.self) { id in
            HStack {
                let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                Text(app?.deletingPathExtension().lastPathComponent ?? id).help(id)
                Spacer()
                Button { ids.remove(id) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(id)")
            }
        }
        Button("Add Apps…", action: choose)
        if let error { Text(error).foregroundStyle(.secondary) }
    }
}

struct ClipboardSettings: View {
    @Binding var options: ClipboardOptions
    let paused: Bool
    @ObservedObject var controller: SettingsController

    var body: some View {
        Section {
            HStack {
                Button("Paste", action: controller.paste)
                Button("Optimize Once", action: controller.optimizeOnce)
                    .disabled(options.image.validation != nil)
            }
            if let notice = controller.clipboardNotice { Text(notice).foregroundStyle(.secondary) }
        } header: {
            Text("Current clipboard")
        } footer: {
            Text("Paste creates a temporary result using the drop zone settings. Optimize Once replaces the copied images using the settings below.")
        }
        Section {
            Toggle("Automatically optimize copied images", isOn: $options.automatic)
            if options.automatic && paused {
                Label("Paused. Resume in Automation.", systemImage: "pause.circle")
                    .foregroundStyle(.secondary)
            }
            Toggle("Include images copied from Photos", isOn: $options.allowPhotos)
            Stepper("Item limit per copy: \(options.limit)", value: $options.limit, in: ClipboardOptions.limitRange)
        } header: {
            Text("Copied images")
        } footer: {
            Text("Plims skips larger selections and leaves newer copies untouched. It keeps no clipboard history.")
        }
        ClipboardImageSettings(image: $options.image)
        Section {
            ExcludedApps(ids: $options.excludedBundleIDs, error: controller.clipboardExclusionError) {
                controller.chooseExcludedApps(forClipboard: true)
            }
        } header: {
            Text("Excluded apps")
        } footer: {
            Text("Plims skips copies from these apps when it can identify the source.")
        }
    }
}

private struct ClipboardImageSettings: View {
    @Binding var image: ImageOptions

    var body: some View {
        Section("Optimized image") {
            Picker("Format", selection: $image.format) {
                ForEach(image.codecs.filter(\.write), id: \.format) { codec in
                    Text(codec.name).tag(codec.format)
                }
            }
            if let target = image.target {
                Picker("Compression", selection: Binding(
                    get: { image.compressionChoice }, set: { image.compression = $0 }
                )) {
                    ForEach(target.choices, id: \.self) { choice in
                        Text(choice.rawValue).tag(choice)
                    }
                }
                .disabled(target.choices.count == 1)
                if image.compressionChoice == .custom {
                    LabeledContent("Quality") {
                        Slider(value: $image.customQuality, in: 1...100, step: 1)
                            .accessibilityLabel("Quality")
                        Text("\(Int(image.customQuality))").monospacedDigit().frame(width: 28)
                    }
                }
                if !target.alpha {
                    Picker("Transparency", selection: $image.background) {
                        Text("Skip transparent images").tag(Background?.none)
                        Text("White background").tag(Background?.some(.white))
                        Text("Black background").tag(Background?.some(.black))
                    }
                }
            }
            Picker("Downscale", selection: Binding<ResizeChoice?>(
                get: { image.action == .resize ? image.resize : nil },
                set: { size in
                    if let size { image.resize = size }
                    image.action = size == nil ? .convert : .resize
                }
            )) {
                Text("Keep original size").tag(ResizeChoice?.none)
                ForEach(ClipboardOptions.sizes, id: \.self) { size in
                    Text(size.rawValue).tag(ResizeChoice?.some(size))
                }
            }
            if image.action == .resize {
                TextField("Maximum pixels", text: $image.pixels)
                    .monospacedDigit()
            }
            if let issue = image.validation {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
    }
}

struct AutomationSettings: View {
    @Binding var options: WatchOptions
    @ObservedObject var controller: SettingsController
    private typealias ViewState<Value> = SwiftUI.State<Value>
    @ViewState private var video = false

    var body: some View {
        Section {
            Toggle("Pause automation", isOn: $options.paused)
            if let notice = controller.automationNotice { Text(notice).foregroundStyle(.secondary) }
        } footer: {
            Text("Pauses watched folders and automatic clipboard processing. Manual actions stay available.")
        }
        folders
        Section("Pending files (\(controller.pendingFiles.count))") {
            if controller.pendingFiles.isEmpty {
                Text("No files waiting.").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(controller.pendingFiles, id: \.self) { url in
                            Label(url.lastPathComponent, systemImage: "clock")
                                .lineLimit(1).truncationMode(.middle).help(url.path)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: CGFloat(min(5, controller.pendingFiles.count)) * 24)
            }
        }
        Section {
            Picker("Media type", selection: $video) {
                Text("Images").tag(false)
                Text("Videos").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            WatchFilterSettings(filter: video ? $options.videos : $options.images, video: video)
                .id(video)
        } header: {
            Text("Folder filters")
        } footer: {
            Text("Separate extensions and relative paths with commas. Empty fields allow all matches. Plims skips files beyond the limit in each folder scan.")
        }
    }

    private var folders: some View {
        Section {
            ForEach(options.folders, id: \.self) { folder in
                HStack {
                    Label(folder.path, systemImage: "folder").lineLimit(1).truncationMode(.middle).help(folder.path)
                    Spacer()
                    if controller.unavailableFolders.contains(folder) {
                        Label("Unavailable", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    Button { options.folders.removeAll { $0 == folder } } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Stop watching \(folder.path)")
                }
            }
            if !controller.unavailableFolders.isEmpty {
                Text("Check folder permissions or choose a smaller local folder.").foregroundStyle(.secondary)
            }
            Button("Add Folders…", action: controller.chooseWatchedFolders)
                .disabled(options.folders.count >= WatchOptions.folderLimit)
            Toggle("Copy watched results to the clipboard", isOn: $options.copyBack)
        } header: {
            Text("Watched folders")
        } footer: {
            Text("Choose local folders, including those for screenshots and screen recordings. Plims processes new and changed files using your Images and Video defaults.")
        }
    }
}

private struct WatchFilterSettings: View {
    @Binding var filter: WatchFilter
    let video: Bool

    var body: some View {
        Toggle(video ? "Process videos" : "Process images", isOn: $filter.enabled)
        if filter.enabled {
            TextField("Extensions", text: $filter.extensions, prompt: Text(video ? "mp4, mov" : "png, jpg"))
            TextField("Filename contains", text: $filter.nameContains, prompt: Text(video ? "Screen Recording" : "Screenshot"))
            bounds("File size (bytes)", min: $filter.minBytes, max: $filter.maxBytes)
            bounds("Long edge (px)", min: $filter.minLongEdge, max: $filter.maxLongEdge)
            Stepper("File limit per scan: \(filter.limit)", value: $filter.limit, in: WatchFilter.limitRange)
            TextField("Excluded paths", text: $filter.excludedPaths, prompt: Text("Exports, Work/Drafts"))
        }
    }

    @ViewBuilder private func bounds(_ label: String, min: Binding<Int>, max: Binding<Int>) -> some View {
        HStack {
            Text(label)
            Spacer()
            HStack(spacing: 6) {
                number("Minimum", value: min).accessibilityLabel("Minimum \(label)")
                Text("–").foregroundStyle(.secondary)
                number("Maximum", value: max).accessibilityLabel("Maximum \(label)")
            }
            .frame(width: 240)
        }
        if max.wrappedValue != 0 && max.wrappedValue < min.wrappedValue {
            Label("Maximum must be at least the minimum.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }
    }

    private func number(_ label: String, value: Binding<Int>) -> some View {
        TextField(label, text: Binding(
            get: { value.wrappedValue == 0 ? "" : String(value.wrappedValue) },
            set: { text in
                if text.isEmpty { value.wrappedValue = 0 }
                else if let number = Int(text), number >= 0 { value.wrappedValue = number }
            }
        ), prompt: Text(label))
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .monospacedDigit()
    }
}
