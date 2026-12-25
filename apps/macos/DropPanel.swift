import AppKit
import SwiftUI
import Carbon.HIToolbox

enum PanelPlacement {
    // All inputs are in AppKit screen points, including on scaled displays.
    static func visibleFrame(at pointer: NSPoint, screens: [(frame: NSRect, visible: NSRect)]) -> NSRect? {
        let match = screens.first { $0.frame.contains(pointer) }
        return match?.visible ?? screens.min {
            distanceSquared(pointer, to: $0.frame) < distanceSquared(pointer, to: $1.frame)
        }?.visible
    }

    private static func distanceSquared(_ point: NSPoint, to rect: NSRect) -> CGFloat {
        let x = max(rect.minX - point.x, point.x - rect.maxX, 0)
        let y = max(rect.minY - point.y, point.y - rect.maxY, 0)
        return x * x + y * y
    }

    static func frame(near pointer: NSPoint, within area: NSRect, count: Int, optionRows: Int = 0,
                      compact: Bool = false, expanded: Bool = false, placement: ResultPlacement = .pointer) -> NSRect {
        let width = min(area.width, 420)
        let controls = CGFloat(optionRows) * 32
        let cards = CGFloat(min(count, compact ? 6 : 3)) * (compact ? 62 : 110)
        let height = min(area.height, count == 0 ? 234 + controls : 188 + cards + (expanded ? 34 + controls : 0))
        var x = (pointer.x - width / 2).rounded()
        var y = (pointer.y + 100 - height).rounded()
        if placement != .pointer {
            x = placement == .topLeft || placement == .bottomLeft ? area.minX + 16 : area.maxX - width - 16
            y = placement == .topLeft || placement == .topRight ? area.maxY - height - 16 : area.minY + 16
        }
        return NSRect(x: min(max(area.minX, x), area.maxX - width),
                      y: min(max(area.minY, y), area.maxY - height), width: width, height: height)
    }

    static func passiveFrame(near pointer: NSPoint, within area: NSRect, atPointer: Bool) -> NSRect {
        let width = min(area.width, 302)
        let height = min(area.height, 134)
        // Leave the pointer clear of a newly appearing panel until the user
        // moves onto the target or holds their reveal modifier.
        let side = pointer.x + width + 28 <= area.maxX ? pointer.x + 28 : pointer.x - width - 28
        let x = atPointer ? pointer.x - width / 2 : side
        return NSRect(x: min(max(area.minX, x), area.maxX - width),
                      y: min(max(area.minY, pointer.y - height / 2), area.maxY - height),
                      width: width, height: height)
    }
}

/// A drag can enter and leave repeatedly. Only a successful perform call consumes it.
@MainActor
final class DropReceiver: NSView {
    var onDrop: (([URL]) -> Void)?
    var onHover: ((Bool) -> Void)?
    var onPreview: (([URL]) -> Void)?
    var isAllowed: () -> Bool = { true }
    private var accepted: Int?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    private func accepts(_ sender: NSDraggingInfo) -> Bool {
        isAllowed() && sender.draggingSequenceNumber != accepted
            && sender.draggingSourceOperationMask.contains(.copy)
            && sender.draggingPasteboard.availableType(from: [.fileURL]) != nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let valid = accepts(sender)
        onHover?(valid)
        if valid { onPreview?(Self.files(on: sender.draggingPasteboard)) }
        return valid ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let valid = accepts(sender)
        onHover?(valid)
        return valid ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { onHover?(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { onHover?(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { accepts(sender) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { onHover?(false) }
        guard accepts(sender) else { return false }
        return receive(sender.draggingPasteboard, sequence: sender.draggingSequenceNumber)
    }

    func receive(_ board: NSPasteboard, sequence: Int) -> Bool {
        // Copy file references synchronously, before Finder clears the drag pasteboard.
        return receive(Self.files(on: board), sequence: sequence)
    }

    static func files(on board: NSPasteboard) -> [URL] {
        board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    func receive(_ urls: [URL], sequence: Int) -> Bool {
        guard sequence != accepted, let onDrop, !urls.isEmpty,
              urls.allSatisfy({ $0.isFileURL && ["", "localhost"].contains($0.host ?? "") })
        else { return false }
        accepted = sequence
        onDrop(urls)
        return true
    }
}

private final class PanelHost: NSHostingView<DropzoneView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class DropPanel: NSPanel {
    private let model: DesktopModel
    private let choose: () -> Void
    var chooseFolder: () -> Void = {}
    var showMenu: () -> Void = {}
    var showSettings: () -> Void = {}
    var pasteImage: () -> Void = {}
    var presentingDialog = false
    var busy: Bool { presentingDialog || model.editingVideo || model.dragging || model.editingItem != nil || model.previewURL != nil }
    private var preview: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private let previewer = DropPreviewer()
    private var passiveAtPointer = false
    private var placingResults = false
    private let receiver = DropReceiver(frame: .zero)
    private var anchor = NSPoint.zero
    private var area = NSRect.zero

    init(model: DesktopModel, choose: @escaping () -> Void) {
        self.model = model
        self.choose = choose
        super.init(contentRect: NSRect(x: 0, y: 0, width: 420, height: 234),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        title = "Plims"
        isFloatingPanel = true
        level = .floating
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = receiver
        receiver.isAllowed = { [weak self] in
            guard let self, !busy else { return false }
            let prefs = model.preferences
            return !model.passive || prefs.revealMode != .optionOnly ||
                NSEvent.modifierFlags.contains(prefs.revealModifier.flags)
        }
        receiver.onHover = { [weak self] active in self?.updateHover(active) }
        receiver.onPreview = { [weak self] urls in
            guard let self, let url = urls.first else { return }
            if BatchRouting.hasBatchHint(urls, threshold: model.preferences.batchThreshold) {
                preview?.cancel()
                model.batchDrop = true
            } else {
                model.videoDrop = VideoOptions.matches(url.path)
                previewName(url)
            }
        }
        receiver.onDrop = { [weak self] urls in
            guard let self else { return }
            let selection = model.settings.forDrop(strong: strongModifierHeld)
            let video = model.videoSettings.forDrop(strong: strongModifierHeld)
            let silent = model.preferences.presentation == .silent
            if !silent { model.passive = false }
            Task {
                if silent { hidePanel() }
                await model.submit(urls, dropped: true, selection: selection, videoSelection: video)
                if silent && model.notice != nil { reveal() }
            }
        }
        model.onCompare = { [weak self] in
            guard let self, !model.preferences.pinned else { return }
            hidePanel()
        }
        model.onCompareExport = { [weak self] in self?.reveal(keyboard: true) }
        model.onLayoutChange = { [weak self] in self?.resizeForResults() }
        model.onSubmission = { [weak self] in self?.submitted() }
        model.onFinished = { [weak self] copied in self?.scheduleHide(copied: copied) }
    }

    private var strongModifierHeld: Bool {
        let modifier = model.preferences.strongModifier
        return modifier != .off && NSEvent.modifierFlags.contains(modifier.flags)
    }

    private func updateHover(_ active: Bool) {
        if model.hovering != active { model.hovering = active }
        let strong = active && strongModifierHeld
        if model.strongDrop != strong { model.strongDrop = strong }
        if !active {
            preview?.cancel()
            model.dropPreview = nil
            model.batchDrop = false
            model.videoDrop = false
        }
    }

    private func previewName(_ url: URL) {
        preview?.cancel()
        let settings = model.videoDrop ? model.settings.forVideo(model.videoSettings) : model.settings
        guard settings.validation == nil, !settings.temporary else { return }
        preview = Task { [weak self, previewer] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let path = await previewer.name(for: url, options: settings)
            guard !Task.isCancelled, let self, model.hovering,
                  (model.videoDrop ? model.settings.forVideo(model.videoSettings) : model.settings) == settings else { return }
            model.dropPreview = path.map { ($0 as NSString).lastPathComponent }
        }
    }

    private func submitted() {
        hideTask?.cancel()
        guard isVisible else { return }
        if model.preferences.presentation == .silent {
            hidePanel()
        } else {
            placingResults = true
            resizeForResults()
        }
    }

    func scheduleHide(copied: Bool) {
        hideTask?.cancel()
        let prefs = model.preferences
        let seconds = copied ? prefs.clipboardHideSeconds : prefs.fileHideSeconds
        guard isVisible, seconds > 0, !prefs.pinned, !model.items.isEmpty else { return }
        hideTask = Task { [weak self] in
            repeat {
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled, let self, isVisible, !model.preferences.pinned else { return }
                if !busy && !model.hovering && !frame.contains(NSEvent.mouseLocation)
                    && NSEvent.pressedMouseButtons == 0 && !model.items.contains(where: { $0.pending })
                    && attachedSheet == nil && NSApp.modalWindow == nil {
                    hidePanel()
                    return
                }
            } while !Task.isCancelled
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func reveal(keyboard: Bool = false) {
        placingResults = false
        if model.passive { model.passive = false }
        hideTask?.cancel()
        let pointer = NSEvent.mouseLocation
        let screens = NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) }
        guard let visible = PanelPlacement.visibleFrame(at: pointer, screens: screens) else { return }
        attach(near: pointer, within: visible)
        // Keep Finder active during a held drag. Only an explicit menu action
        // without a held mouse button can give keyboard focus to the panel.
        orderFrontRegardless()
        if keyboard && NSEvent.pressedMouseButtons == 0 { makeKey() }
    }

    func revealForDrag(atPointer: Bool, retarget: Bool) {
        guard !busy, !isVisible || model.passive else { return }
        let point = NSEvent.mouseLocation
        let screens = NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) }
        guard let visible = PanelPlacement.visibleFrame(at: point, screens: screens),
              !isVisible || retarget || visible != area else { return }
        passiveAtPointer = atPointer
        model.passive = true
        attach(near: point, within: visible)
        orderFrontRegardless()
    }

    func endPassiveReveal() {
        if model.passive { hidePanel() }
    }

    func attach(near point: NSPoint, within visible: NSRect) {
        anchor = point
        area = visible
        resizeForResults()
        if receiver.subviews.isEmpty {
            let view = DropzoneView(model: model, preferences: model.preferences, choose: choose, hide: { [weak self] in self?.hidePanel() },
                                    chooseFolder: chooseFolder, showMenu: showMenu, showSettings: showSettings)
            let hosting = PanelHost(rootView: view)
            hosting.sizingOptions = []
            hosting.frame = receiver.bounds
            hosting.autoresizingMask = [.width, .height]
            receiver.addSubview(hosting)
        }
        model.setVisible(true)
    }

    func resizeForResults() {
        guard !area.isEmpty else { return }
        let prefs = model.preferences
        if model.items.isEmpty { placingResults = false }
        let placement = placingResults ? prefs.placement : .pointer
        let target = placement != .pointer && !prefs.followCursor ? NSScreen.screens.first?.visibleFrame ?? area : area
        let rect = model.passive
            ? PanelPlacement.passiveFrame(near: anchor, within: area, atPointer: passiveAtPointer)
            : PanelPlacement.frame(near: anchor, within: target, count: model.items.count,
                                   optionRows: model.settings.rows, compact: model.compact,
                                   expanded: model.optionsExpanded, placement: placement)
        if frame != rect { setFrame(rect, display: isVisible) }
    }

    func hidePanel() {
        hideTask?.cancel()
        preview?.cancel()
        model.setVisible(false)
        orderOut(nil)
        receiver.subviews.forEach { $0.removeFromSuperview() }
        area = .zero
        if model.passive { model.passive = false }
    }

    override func cancelOperation(_ sender: Any?) {
        if model.previewURL != nil { model.previewURL = nil }
        else if model.selectedID != nil && !model.hovering { model.selectedID = nil }
        else { hidePanel() }
    }

    // Accessory panels can receive key-down directly without a main menu.
    // Respect alternate Latin layouts and support Command shortcuts while a
    // non-Latin input source or Caps Lock is active.
    static func command(key: String, keyCode: Int, modifiers: NSEvent.ModifierFlags) -> String? {
        guard modifiers.intersection([.command, .shift, .control, .option]) == .command else { return nil }
        if key.count == 1, key.first?.isASCII == true { return key.lowercased() }
        switch keyCode {
        case kVK_ANSI_O: return "o"
        case kVK_ANSI_V: return "v"
        case kVK_ANSI_W: return "w"
        case kVK_ANSI_Q: return "q"
        default: return nil
        }
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, attachedSheet == nil else { return false }
        let key = event.charactersIgnoringModifiers ?? ""
        let code = Int(event.keyCode)
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        switch Self.command(key: key, keyCode: code, modifiers: flags) {
        case "o": choose()
        case "v" where !(firstResponder is NSTextView) && !busy: pasteImage()
        case "w": hidePanel()
        case "q": NSApp.terminate(nil)
        case ",": showSettings()
        default:
            guard !(firstResponder is NSTextView) else { return false }
            if flags.isEmpty {
                switch code {
                case kVK_Escape: cancelOperation(nil)
                case kVK_UpArrow: model.selectNext(by: -1)
                case kVK_DownArrow: model.selectNext(by: 1)
                case kVK_LeftArrow, kVK_RightArrow:
                    let choices = PanelAction.allCases
                    guard model.showsOptions, let index = choices.firstIndex(of: model.settings.action) else { return false }
                    model.settings.action = choices[(index + (code == kVK_LeftArrow ? -1 : 1) + choices.count) % choices.count]
                case kVK_Return where model.selected == nil: choose()
                default:
                    guard let selection = model.selected else { return false }
                    switch code {
                    case kVK_Space: model.perform(.quickLook, on: selection)
                    case kVK_Return: model.perform(.rename, on: selection)
                    case kVK_Delete: model.perform(.dismiss, on: selection)
                    default: return false
                    }
                }
            } else if flags == .command && code == kVK_ANSI_Z && model.canRestore {
                model.restoreLast()
            } else if let selection = model.selected {
                let action: ResultAction
                switch (flags, code) {
                case (.command, kVK_ANSI_C): action = .copy
                case (.command, kVK_ANSI_R): action = .reveal
                case (.command, kVK_ANSI_E): action = .edit
                case (.command, kVK_ANSI_F): action = .fit
                case (.command, kVK_ANSI_K): action = .compare
                case (.command, kVK_ANSI_Period): action = .cancel
                case ([.command, .shift], kVK_ANSI_R): action = .retry
                case ([.command, .shift], kVK_ANSI_S): action = .saveAs
                default: return false
                }
                model.perform(action, on: selection)
            } else { return false }
        }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleShortcut(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if !handleShortcut(event) { super.sendEvent(event) }
    }
}

/// Serial inspection bounds the cost of rapid drag enter/exit events.
private actor DropPreviewer {
    func name(for url: URL, options: ImageOptions) -> String? {
        guard !Task.isCancelled else { return nil }
        if options.video != nil {
            return BatchPlanner(memoryMib: 64).preview(source: url.path, export: options.batchExport).path
        }
        return desktopOutputPreview(source: url.path, request: options.request, outputDirectory: options.directory?.path,
                                    nameTemplate: options.nameTemplate.isEmpty ? nil : options.nameTemplate)
    }
}
