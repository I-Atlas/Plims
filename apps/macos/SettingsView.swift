import ServiceManagement
import SwiftUI

enum SettingsSection: String, CaseIterable {
    case general = "General", files = "File Handling", images = "Images", video = "Video"
    case clipboard = "Clipboard", automation = "Automation", drop = "Drop Zone"
    case results = "Floating Results", batch = "Batch", performance = "Performance"
    case shortcuts = "Keyboard Shortcuts", about = "About"

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .files: "folder"
        case .images: "photo"
        case .video: "film"
        case .clipboard: "clipboard"
        case .automation: "folder.badge.gearshape"
        case .drop: "arrow.down.to.line"
        case .results: "rectangle.stack"
        case .batch: "square.stack"
        case .performance: "gauge.with.dots.needle.67percent"
        case .shortcuts: "keyboard"
        case .about: "info.circle"
        }
    }

    private var keywords: String {
        switch self {
        case .general: "appearance light dark system startup login launch menu bar language english"
        case .files: "save destination folder export output name filename template collision originals temporary"
        case .images: "adaptive fit to size limit kb mb jpeg jpg png webp convert format resize crop quality compression optimize web ready exif metadata color transparency animation"
        case .video: "fit to size limit kb mb movie mp4 mov m4v h.264 hevc audio aac quality bitrate size fps frame rate hardware software encoder acceleration destination"
        case .clipboard: "paste optimize once automatic monitoring copied photos image compression quality format downscale resize width height long edge item limit exclude app exceptions"
        case .automation: "watch folders pause resume pending queue screenshots screen recordings filters image video name filename extensions size resolution count path exclusions copy back"
        case .drop: "reveal automatic manual modifier command option strong exclude exception app pin clipboard copy"
        case .results: "full compact silent threshold copy buttons preview timer hide clipboard drag dismiss placement cursor display corner"
        case .batch: "large drop selection threshold window files folders subfolders queue limits defaults presets saved recent settings"
        case .performance: "workers memory budget limit parallel cache cleanup temporary"
        case .shortcuts: "reveal global hotkey key combination conflict remap disable"
        case .about: "version license gpl repository source github notices"
        }
    }

    func matches(_ text: String) -> Bool {
        let terms = rawValue + " " + keywords
        return text.split(whereSeparator: \.isWhitespace).allSatisfy { terms.localizedCaseInsensitiveContains($0) }
    }
}

struct SettingsView: View {
    // Select the SwiftUI property wrapper explicitly for builds without macro plugins.
    private typealias ViewState<Value> = SwiftUI.State<Value>
    @ObservedObject var preferences: Preferences
    @ObservedObject var controller: SettingsController
    @ViewState private var section = SettingsSection.general
    @ViewState private var query = ""
    @ViewState private var confirmReset = false
    @ViewState private var confirmCleanup = false
    @ViewState private var cleaning = false
    @ViewState private var cleanupMessage: String?
    @ViewState private var removingPreset: BatchPreset?
    @FocusState private var searching: Bool

    private var matches: [SettingsSection] { SettingsSection.allCases.filter { $0.matches(query) } }
    private var selection: SettingsSection? { matches.contains(section) ? section : matches.first }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            if let selection {
                VStack(alignment: .leading, spacing: 0) {
                    Text(selection.rawValue)
                        .font(.title2.weight(.semibold))
                        .padding(.leading, 22)
                        .padding(.top, 20)
                        .accessibilityAddTraits(.isHeader)
                    Form {
                        switch selection {
                        case .general: general
                        case .files: files
                        case .images: images
                        case .video:
                            Section {
                                VideoControls(settings: $preferences.videoOptions).padding(.vertical, 6)
                            } header: {
                                Text("Video export")
                            } footer: {
                                Text("Use MP4 and H.264 for compatibility. HDR, extra tracks and unsupported audio need a separate workflow. Plims leaves these files unchanged.")
                            }
                        case .clipboard:
                            ClipboardSettings(options: $preferences.clipboardOptions,
                                              paused: preferences.watchOptions.paused, controller: controller)
                        case .automation:
                            AutomationSettings(options: $preferences.watchOptions, controller: controller)
                        case .drop: drop
                        case .results: results
                        case .batch: batch
                        case .performance: performance
                        case .shortcuts: shortcuts
                        case .about: about
                        }
                    }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .id(selection)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
            } else {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 700, minHeight: 450)
        .alert("Reset Plims settings?", isPresented: $confirmReset) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                controller.reset()
                query = ""
                section = .general
                cleanupMessage = nil
            }
        } message: {
            Text("Restore all defaults, stop monitoring the clipboard and folders, and remove saved batch presets. Your files will stay in place.")
        }
    }

    private var sidebar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search settings", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onSubmit {
                        if let selection { section = selection }
                        searching = false
                    }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(7)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 12)
            .padding(.top, 13)
            List(matches, id: \.self, selection: Binding(
                get: { selection }, set: { if let value = $0 { section = value } }
            )) { page in
                Label(page.rawValue, systemImage: page.icon)
                    .tag(page)
                    .padding(.vertical, 3)
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            Divider()
            Button("Reset Settings…") { confirmReset = true }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 14)
                .padding(.bottom, 14)
        }
        .frame(width: 210)
        .background(.regularMaterial)
        .background {
            Button("Find") { searching = true }
                .keyboardShortcut("f")
                .hidden()
        }
    }

    @ViewBuilder private var general: some View {
        Section("Appearance") {
            Picker("Appearance", selection: $preferences.appearance) {
                ForEach(AppAppearance.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            SettingsPreview(preferences: preferences)
        }
        Section {
            Toggle("Launch Plims at login", isOn: Binding(
                get: { controller.loginRequested }, set: controller.setLogin
            ))
            if controller.loginStatus == .requiresApproval || controller.loginError != nil {
                Text(controller.loginError ?? "Allow Plims in Login Items or start it manually.")
                    .foregroundStyle(.secondary)
                Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
            }
            Toggle("Show the drop zone on launch", isOn: $preferences.showOnLaunch)
        } header: {
            Text("Startup")
        } footer: {
            Text("Open Plims from the menu bar at any time.")
        }
        LabeledContent("Language", value: "English")
    }

    @ViewBuilder private var files: some View {
        Section {
            Picker("Save images", selection: Binding(
                get: { preferences.outputPolicy },
                set: { policy in
                    if policy == .folder && preferences.folder == nil { controller.chooseFolder() }
                    else { preferences.outputPolicy = policy }
                }
            )) {
                ForEach(OutputPolicy.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if preferences.outputPolicy == .folder {
                HStack {
                    Text(preferences.folder?.path ?? "Choose a folder to continue")
                        .lineLimit(1).truncationMode(.middle)
                        .help(preferences.folder?.path ?? "")
                    Spacer()
                    Button("Change…", action: controller.chooseFolder)
                }
            }
        } header: {
            Text("Destination")
        } footer: {
            Text(preferences.outputPolicy == .temporary
                ? "Use Save As to keep a permanent copy before clearing temporary exports."
                : "Plims always creates a separate file. Your original stays unchanged.")
        }
        Section("File names") {
            TextField("Template", text: $preferences.nameTemplate, prompt: Text("{name}.plims.{ext}"))
                .autocorrectionDisabled()
            Menu("Use a template") {
                Button("Default") { preferences.nameTemplate = "" }
                ForEach(["{name}-optimized.{ext}", "{name}-{width}x{height}.{ext}", "{year}/{month}/{name}.{ext}"],
                        id: \.self) { template in
                    Button(template) { preferences.nameTemplate = template }
                }
            }
            if let example = outputNamePreview(source: "Beach.png", outputDirectory: nil,
                nameTemplate: preferences.nameTemplate.isEmpty ? nil : preferences.nameTemplate,
                format: .webp, width: 1920, height: 1280) {
                LabeledContent("Example", value: example)
                let stem = (example as NSString).deletingPathExtension
                LabeledContent("If already taken", value: stem + "-1.webp")
            } else {
                Label("Use a relative name ending in .{ext}. Check the placeholders and folder names.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Text("Available placeholders include {name}, {ext}, {width}, {height}, {year} and {month}.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var images: some View {
        Section {
            ExportControls(settings: $preferences.imageOptions, chooseFolder: {}, showDestination: false)
                .padding(.vertical, 5)
            if let issue = preferences.imageOptions.validation {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        } header: {
            Text("Default action")
        } footer: {
            Text("Change these defaults for future drops and selections. You can adjust individual exports in the drop zone.")
        }
        Section("Image handling") {
            LabeledContent("Metadata", value: "Remove EXIF and location")
            LabeledContent("Color", value: "Keep supported RGB profiles")
            LabeledContent("Animated images", value: "Reject without saving")
        }
    }

    @ViewBuilder private var drop: some View {
        Section("Activation") {
            Picker("Reveal the drop zone", selection: $preferences.revealMode) {
                ForEach(RevealMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if preferences.revealMode != .manual {
                Picker("Reveal at pointer", selection: $preferences.revealModifier) {
                    ForEach(DropModifier.allCases.filter { $0 != .off }, id: \.self) { modifier in
                        Text(modifier.rawValue).tag(modifier).disabled(modifier == preferences.strongModifier)
                    }
                }
            }
            Toggle("Pin the drop zone", isOn: $preferences.pinned)
        }
        Section {
            Picker("Strong compression for one drop", selection: $preferences.strongModifier) {
                ForEach(DropModifier.allCases, id: \.self) { modifier in
                    Text(modifier.rawValue).tag(modifier).disabled(modifier == preferences.revealModifier)
                }
            }
            Toggle("Copy results to the clipboard", isOn: $preferences.autoCopy)
        } header: {
            Text("On drop")
        } footer: {
            Text("Hold the chosen key while dropping to use stronger compression for JPEG and WebP. Web ready stays lossless.")
        }
        Section("Exclude from automatic reveal") {
            ExcludedApps(ids: $preferences.excludedBundleIDs, error: controller.exclusionError) {
                controller.chooseExcludedApps(forClipboard: false)
            }
        }
    }

    @ViewBuilder private var results: some View {
        Section("Display") {
            Picker("Presentation", selection: $preferences.presentation) {
                ForEach(ResultPresentation.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if preferences.presentation == .automatic {
                Stepper("Switch to compact at \(preferences.compactThreshold) files",
                        value: $preferences.compactThreshold, in: 2...30)
            }
            if preferences.presentation == .silent {
                Text("Open Plims from the menu bar to see results.").foregroundStyle(.secondary)
            } else {
                SettingsPreview(preferences: preferences)
            }
        }
        Section("Position and dismissal") {
            Picker("Position", selection: $preferences.placement) {
                ForEach(ResultPlacement.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if preferences.placement != .pointer {
                Toggle("Use the display under the pointer", isOn: $preferences.followCursor)
            }
            timer("Hide file results", seconds: $preferences.fileHideSeconds)
            timer("Hide copied results", seconds: $preferences.clipboardHideSeconds)
            Toggle("Dismiss after a successful drag", isOn: $preferences.dismissAfterDrag)
        }
        Section("Quick actions") {
            ForEach(ResultButton.allCases, id: \.self) { button in
                Toggle(isOn: Binding(
                    get: { preferences.buttons.contains(button) },
                    set: { enabled in
                        if enabled { preferences.buttons.insert(button) }
                        else { preferences.buttons.remove(button) }
                    }
                )) { Label(button.rawValue, systemImage: button.symbol) }
            }
        }
    }

    private func timer(_ title: String, seconds: Binding<Int>) -> some View {
        Picker(title, selection: seconds) {
            Text("Never").tag(0)
            ForEach([3, 5, 10, 15, 30, 60], id: \.self) { Text("\($0) seconds").tag($0) }
        }
    }

    @ViewBuilder private var batch: some View {
        Section {
            Stepper("Open Batch at \(preferences.batchThreshold) files",
                    value: $preferences.batchThreshold, in: Preferences.batchThresholdRange)
            Toggle("Keep subfolders in the output folder", isOn: $preferences.preserveFolders)
        } header: {
            Text("New batches")
        } footer: {
            Text("Folders and mixed selections open in Batch with separate image and video settings.")
        }
        Section {
            Stepper("Files in progress or queued per batch: \(preferences.batchLimit)",
                    value: $preferences.batchLimit, in: Preferences.batchLimitRange)
        } header: {
            Text("Queue")
        } footer: {
            Text("Applies to the next run. Performance settings determine how many files can run at once.")
        }
        Section("Saved presets") {
            if preferences.batchPresets.isEmpty {
                Text("Choose Save Preset in the Batch window to reuse your settings.").foregroundStyle(.secondary)
            }
            ForEach(preferences.batchPresets) { preset in
                HStack {
                    Label(preset.name, systemImage: preset.scope.symbol)
                        .lineLimit(1).truncationMode(.middle).help(preset.name)
                    Spacer()
                    Text(preset.scope.rawValue).foregroundStyle(.secondary)
                    Button { removingPreset = preset } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove \(preset.name)")
                }
            }
            if preferences.recentBatch != nil {
                Button("Forget Last Batch Settings") { preferences.recentBatch = nil }
            }
        }
        .alert("Remove this preset?", isPresented: Binding(
            get: { removingPreset != nil }, set: { if !$0 { removingPreset = nil } }
        ), presenting: removingPreset) { preset in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { preferences.batchPresets.removeAll { $0.id == preset.id } }
        } message: { preset in
            Text("“\(preset.name)” will no longer appear in Batch. Existing files will stay in place.")
        }
    }

    @ViewBuilder private var performance: some View {
        Section {
            Stepper("Workers: \(preferences.workers)", value: $preferences.workers, in: 1...4)
            Stepper("Memory per worker: \(preferences.memoryMB) MiB", value: $preferences.memoryMB, in: 64...512, step: 64)
        } header: {
            Text("Processing limits")
        } footer: {
            Text("Restart Plims to apply these limits. Lower memory limits can prevent large images from processing.")
        }

        if let cleanCache = controller.cleanCache {
            Section("Temporary exports") {
                Button("Clear Temporary Exports…") { confirmCleanup = true }
                    .disabled(cleaning)
                    .alert("Clear unused temporary exports?", isPresented: $confirmCleanup) {
                        Button("Cancel", role: .cancel) {}
                        Button("Clear", role: .destructive) {
                            cleaning = true
                            Task {
                                cleanupMessage = await cleanCache()
                                cleaning = false
                            }
                        }
                    } message: {
                        Text("Plims will keep originals, permanent exports and files in use.")
                    }
                if let cleanupMessage { Text(cleanupMessage).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private var shortcuts: some View {
        let shortcut = controller.shortcut
        Section("Global shortcut") {
            Picker("Show Plims", selection: Binding(
                get: { shortcut.displayName }, set: shortcut.selectShortcut
            )) {
                ForEach(shortcut.shortcutNames, id: \.self) { Text($0).tag($0) }
            }
            if shortcut.conflict {
                Label("This shortcut is unavailable. Choose another or open Plims from the menu bar.",
                      systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("Retry Shortcut", action: shortcut.retryShortcut)
            }
        }
        Section("In the drop zone") {
            LabeledContent("Choose files", value: "⌘O")
            LabeledContent("Paste", value: "⌘V")
            LabeledContent("Quick Look", value: "Space")
            LabeledContent("Copy result", value: "⌘C")
            LabeledContent("Hide Plims", value: "⌘W")
        }
    }

    @ViewBuilder private var about: some View {
        Section("Plims") {
            LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development")
            LabeledContent("Platform", value: "macOS · Apple Silicon")
            Text("Plims processes images and videos locally on your Mac.").foregroundStyle(.secondary)
            Link("GitHub repository", destination: URL(string: "https://github.com/I-Atlas/Plims")!)
        }
        Section("Licenses and notices") {
            Link("GNU General Public License v3", destination: URL(string: "https://github.com/I-Atlas/Plims/blob/main/LICENSE")!)
            Text("Image processing uses image, image-webp, png and zune-jpeg under their MIT license options.")
            Link("Codec details and attribution", destination: URL(string: "https://github.com/I-Atlas/Plims#codec-selection")!)
        }
    }
}

private struct SettingsPreview: View {
    @ObservedObject var preferences: Preferences

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "photo")
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 36, height: 36)
                .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 3) {
                Text("Beach.webp").fontWeight(.medium)
                if preferences.presentation != .compact {
                    Text("1920 × 1280   ·   360 KB → 216 KB").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            ForEach(ResultButton.allCases.filter(preferences.buttons.contains), id: \.self) { action in
                Image(systemName: action.symbol).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example result with \(preferences.buttons.count) quick actions")
    }
}
