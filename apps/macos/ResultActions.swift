import AppKit
import Darwin
import UniformTypeIdentifiers

enum ResultAction: String {
    case copy = "Copy Result", quickLook = "Quick Look", saveAs = "Save As…", reveal = "Reveal in Finder"
    case share = "Share…", rename = "Rename…", retry = "Retry", cancel = "Cancel job", dismiss = "Dismiss"
    case previewOriginal = "Quick Look Original"
    case compare = "Compare…", fit = "Fit to Size…"
    case edit = "Edit Export…", reset = "Run Initial Settings"

    var symbol: String {
        switch self {
        case .quickLook, .previewOriginal: ResultButton.quickLook.symbol
        case .reveal: ResultButton.reveal.symbol
        case .copy: ResultButton.copy.symbol
        case .share: ResultButton.share.symbol
        case .saveAs: ResultButton.saveAs.symbol
        case .rename: "pencil"
        case .edit: "slider.horizontal.3"
        case .compare: "rectangle.split.2x1"
        case .fit: "arrow.down.right.and.arrow.up.left"
        case .retry: "arrow.clockwise"
        case .reset: "arrow.counterclockwise"
        case .cancel: "stop.circle"
        case .dismiss: "xmark"
        }
    }

    var help: String {
        switch self {
        case .quickLook: "Quick Look  Space"
        case .reveal: "Reveal in Finder  ⌘R"
        case .copy: "Copy Result  ⌘C"
        case .saveAs: "Save As…  ⇧⌘S"
        case .retry: "Retry from original  ⇧⌘R"
        case .compare: "Compare with original  ⌘K"
        case .fit: "Fit to Size  ⌘F"
        case .edit: "Change format, quality, size or crop  ⌘E"
        case .cancel: "Cancel unfinished items in this job  ⌘."
        case .dismiss: "Dismiss and keep the file  ⌫"
        default: rawValue
        }
    }
}

extension DesktopModel {
    /// Resolve the current destination at the time of the command, even when
    /// the user has left a menu open across a rename, retry or dismissal.
    func perform(_ action: ResultAction, on selection: CardItem) {
        guard let item = items.first(where: { $0.id == selection.id }) else { return }
        selectedID = item.id
        if item.pending {
            if action == .cancel { cancel(item) }
            return
        }
        switch action {
        case .cancel: break
        case .dismiss: dismiss(item)
        case .retry: rerun(item, options: options(for: item))
        case .reset: rerun(item, options: initialOptions(for: item))
        case .edit, .fit:
            fittingResult = action == .fit
            editingItem = item
        case .compare:
            guard let path = item.resultPath, let bytes = item.outputBytes else { return }
            let original = URL(fileURLWithPath: item.source)
            let options = options(for: item).comparisonOptions(for: item)
            onCompare?()
            comparison.show(original: original, saved: URL(fileURLWithPath: path), options: options, bytes: bytes) {
                [weak self] changed in
                guard let self else { return }
                onCompareExport?()
                // If the card was dismissed while comparing, the explicit
                // export still runs from the captured original.
                let current = items.first { $0.id == item.id }
                Task {
                    await self.submit([original], dropped: false, selection: changed, replacing: current)
                    self.releasePastedInputs()
                }
            }
        case .copy: copyResult(item)
        case .reveal: reveal(item)
        case .previewOriginal:
            guard item.video != nil else { return }
            let url = URL(fileURLWithPath: item.source)
            previewURL = previewURL == url ? nil : url
        case .quickLook, .share, .rename, .saveAs:
            guard let path = item.resultPath else { return }
            let url = URL(fileURLWithPath: path)
            switch action {
            case .quickLook: previewURL = previewURL == url ? nil : url
            case .share:
                guard let anchor = NSApp.windows.first(where: { $0 is DropPanel && $0.isVisible })?.contentView
                else { return }
                let picker = NSSharingServicePicker(items: [url as NSURL])
                let point = anchor.convert(anchor.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
                let rect = anchor.bounds.contains(point) ? NSRect(origin: point, size: .zero) : anchor.bounds
                picker.show(relativeTo: rect, of: anchor, preferredEdge: .maxY)
            case .rename: renameResult(item, url: url)
            case .saveAs: saveResult(item, url: url)
            default: break
            }
        }
    }

    func convert(_ item: CardItem, to codec: DesktopCodec) {
        guard !item.pending, !item.isVideo, codec.write, codec.format != item.outputFormat,
              items.contains(where: { $0.id == item.id }) else { return }
        selectedID = item.id
        var settings = options(for: item)
        if settings.action == .webReady {
            // Preserve the preset's fit bounds while selecting a new format.
            settings.action = .resize
            settings.resize = .fit
            settings.pixels = "1920"
            settings.height = "1920"
            settings.compression = .lossless
        } else if settings.action == .optimize {
            settings.action = .convert
            if settings.strongOptimize { settings.compression = .strong }
        }
        settings.strongOptimize = false
        settings.format = codec.format
        if !codec.alpha && item.inputTransparent != false {
            let alert = NSAlert()
            alert.messageText = "Choose a background"
            alert.informativeText = "\(codec.name) can’t keep transparency. Choose how to fill transparent pixels."
            alert.addButton(withTitle: "White")
            alert.addButton(withTitle: "Black")
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn: settings.background = .white
            case .alertSecondButtonReturn: settings.background = .black
            default: return
            }
        }
        rerun(item, options: settings)
    }

    private func renameResult(_ item: CardItem, url: URL) {
        guard !dragging, !items.contains(where: { $0.source == url.path }), lastDismissed?.source != url.path else {
            notice = "This result is in use. Save a copy instead."
            return
        }
        let prompt = NSAlert()
        prompt.messageText = "Rename result"
        prompt.informativeText = "Plims keeps the .\(url.pathExtension) extension and leaves the original unchanged."
        let stem = url.deletingPathExtension().lastPathComponent
        let field = NSTextField(string: stem)
        field.frame.size = NSSize(width: 290, height: 24)
        prompt.accessoryView = field
        prompt.window.initialFirstResponder = field
        prompt.addButton(withTitle: "Rename")
        prompt.addButton(withTitle: "Cancel")
        guard prompt.runModal() == .alertFirstButtonReturn, field.stringValue != stem,
              items.contains(item) else { return }
        let name = field.stringValue
        Task {
            do {
                let target = try await ResultFiles.shared.rename(item, stem: name)
                renamed(item, to: target)
            } catch {
                notice = "Can’t rename this result. Choose a valid, unused name."
            }
        }
    }

    private func saveResult(_ item: CardItem, url: URL) {
        let picker = NSSavePanel()
        picker.title = "Save a Copy"
        picker.nameFieldStringValue = url.lastPathComponent
        picker.canCreateDirectories = true
        picker.message = "Choose a new filename. Existing files are kept."
        if let type = UTType(filenameExtension: url.pathExtension) { picker.allowedContentTypes = [type] }
        guard picker.runModal() == .OK, let target = picker.url else { return }
        Task {
            do {
                try await ResultFiles.shared.save(item, to: target)
                notice = "Saved \(target.lastPathComponent)."
            } catch {
                notice = "Can’t save a copy. Choose an unused name and a writable folder."
            }
        }
    }
}

/// All file mutations are off the main actor. Never overwrite another export,
/// an original or a competitor that appeared while a dialog was open.
actor ResultFiles {
    static let shared = ResultFiles()

    private func verifiedOutput(_ item: CardItem) throws -> (URL, Int32) {
        guard let path = item.resultPath, path != item.source, let size = item.outputBytes else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        var info = stat(), original = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              stat(item.source, &original) != 0 || info.st_dev != original.st_dev || info.st_ino != original.st_ino,
              info.st_size > 0, UInt64(info.st_size) == size else {
            close(fd)
            throw CocoaError(.fileReadCorruptFile)
        }
        return (URL(fileURLWithPath: path), fd)
    }

    func rename(_ item: CardItem, stem: String) throws -> URL {
        let name = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."),
              name.rangeOfCharacter(from: .controlCharacters.union(CharacterSet(charactersIn: "/:"))) == nil
        else { throw CocoaError(.fileWriteInvalidFileName) }
        let (source, fd) = try verifiedOutput(item)
        defer { close(fd) }
        let parent = source.deletingLastPathComponent()
        let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard directory >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(directory) }
        let target = parent.appendingPathComponent(name).appendingPathExtension(source.pathExtension)
        guard target.path != item.source, matches(fd, in: directory, named: source.lastPathComponent),
              renameatx_np(directory, source.lastPathComponent, directory, target.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            throw CocoaError(.fileWriteFileExists)
        }
        return target
    }

    func save(_ item: CardItem, to target: URL) throws {
        guard target.isFileURL, ["", "localhost"].contains(target.host ?? ""),
              target.standardizedFileURL.path != item.source else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let (_, source) = try verifiedOutput(item)
        defer { close(source) }
        let directory = open(target.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(directory) }
        let name = ".plims-save-\(UUID().uuidString).part"
        let stage = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard stage >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(stage) }
        var copied = stat()
        guard fcopyfile(source, stage, nil, copyfile_flags_t(COPYFILE_DATA)) == 0,
              fstat(stage, &copied) == 0, UInt64(exactly: copied.st_size) == item.outputBytes,
              fsync(stage) == 0, matches(stage, in: directory, named: name),
              renameatx_np(directory, name, directory, target.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            if matches(stage, in: directory, named: name) { unlinkat(directory, name, 0) }
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private func matches(_ fd: Int32, in directory: Int32, named name: String) -> Bool {
        var handle = stat(), path = stat()
        return fstat(fd, &handle) == 0 && fstatat(directory, name, &path, AT_SYMLINK_NOFOLLOW) == 0
            && handle.st_ino == path.st_ino && handle.st_dev == path.st_dev
    }
}
