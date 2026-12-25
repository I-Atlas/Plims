import SwiftUI

struct DropzoneView: View {
    @ObservedObject var model: DesktopModel
    @ObservedObject var preferences: Preferences
    let choose: () -> Void
    let hide: () -> Void
    let chooseFolder: () -> Void
    let showMenu: () -> Void
    let showSettings: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasResults: Bool { !model.items.isEmpty && !model.passive }
    private var accent: Color {
        scheme == .dark ? .mint : Color(red: 0.02, green: 0.43, blue: 0.41)
    }

    var body: some View {
        VStack(spacing: 10) {
            if model.passive {
                dropTarget
            } else {
                header
                if model.showsOptions {
                    ExportControls(settings: $model.settings, chooseFolder: chooseFolder)
                }
                dropTarget
                footer
                if hasResults { ResultsView(model: model, preferences: preferences, compact: model.compact) }
            }
        }
        .padding(.horizontal, model.passive ? 10 : 16)
        .padding(.top, model.passive ? 10 : 12)
        .padding(.bottom, model.passive ? 10 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(.primary.opacity(0.10)))
        .tint(accent)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text("Plims").font(.system(size: 14, weight: .semibold))
            Spacer()
            if !model.shortcut.isEmpty {
                Text(model.shortcut)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .help("Change the shortcut in Settings")
            }
            if hasResults {
                tool("slider.horizontal.3", "Export options", active: model.optionsExpanded) {
                    model.optionsExpanded.toggle()
                }
            } else if model.canRestore {
                tool("arrow.uturn.backward", "Restore last result  ⌘Z", action: model.restoreLast)
            }
            tool("film", "Video export settings", active: model.editingVideo) {
                model.editingVideo.toggle()
            }
            .popover(isPresented: $model.editingVideo, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Video export").font(.headline)
                        Spacer()
                        Button("Done") { model.editingVideo = false }.keyboardShortcut(.defaultAction)
                    }
                    VideoControls(settings: $model.videoSettings)
                    Button("Use video defaults") { model.videoSettings = preferences.videoOptions }
                        .buttonStyle(.link)
                }
                .frame(width: 335).padding(18)
            }
            tool(preferences.pinned ? "pin.fill" : "pin", preferences.pinned ? "Unpin" : "Keep open",
                 active: preferences.pinned) { preferences.pinned.toggle() }
            tool("gearshape", "Settings  ⌘,", action: showSettings)
            tool("ellipsis.circle", "Plims menu", action: showMenu)
            tool("xmark.circle.fill", "Hide Plims  ⌘W", action: hide)
        }
        .frame(height: 24)
    }

    private func tool(_ symbol: String, _ label: String, active: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(active ? accent : .secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private var issue: String? {
        if model.batchDrop { return nil }
        if model.videoDrop { return model.videoSettings.validation }
        return model.settings.validation ?? model.videoSettings.validation
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if let issue {
                Text(issue).font(.system(size: 11)).foregroundStyle(.orange)
            } else if let notice = model.notice {
                Text(notice)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(2)
                    .help(notice)
                Button { model.notice = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss message")
            } else {
                Text(model.videoDrop ? model.videoSettings.title : model.dropOptions.summary)
                    .foregroundStyle(.secondary)
                    .font(.system(size: 12))
            }
            Spacer(minLength: 0)
            Button("Choose Files…", action: choose)
                .keyboardShortcut("o")
        }
        .frame(height: 26)
    }

    private var prompt: String {
        if let issue { return issue }
        if model.hovering {
            if model.batchDrop { return "Release to review in Batch" }
            return model.dropPreview.map { "Release to save as \($0)" } ?? "Release to start"
        }
        if model.passive { return "\(model.settings.inputs) · \(model.settings.destinationLabel)" }
        return "Drop images or video · \(model.videoSettings.title)"
    }

    private var dropTarget: some View {
        Button(action: choose) {
            let layout = hasResults ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 7))
            layout {
                Image(systemName: model.hovering ? "arrow.down.to.line" : "photo.on.rectangle.angled")
                    .font(.system(size: hasResults ? 24 : 28, weight: .medium))
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                VStack(alignment: hasResults ? .leading : .center, spacing: 3) {
                    let strong = model.strongDrop && (model.settings.action == .optimize ||
                        (model.settings.hasTarget && model.settings.target?.quality == true))
                    Text(model.batchDrop ? "Batch" : model.videoDrop ?
                         model.videoSettings.title + (model.strongDrop ? " · Strong" : "") :
                         model.settings.title + (strong ? " · Strong" : ""))
                        .font(.system(size: hasResults ? 14 : 16, weight: .semibold))
                        .minimumScaleFactor(0.8)
                    Text(verbatim: prompt)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .truncationMode(.middle)
                        .help(prompt)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(accent.opacity(model.hovering ? 0.16 : 0.065), in: RoundedRectangle(cornerRadius: 13))
            .overlay {
                RoundedRectangle(cornerRadius: 13)
                    .strokeBorder(accent.opacity(model.hovering ? 1 : 0.55),
                                  style: StrokeStyle(lineWidth: model.hovering ? 2 : 1.25, dash: model.hovering ? [] : [5, 4]))
            }
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: model.hovering)
        }
        .frame(height: model.passive ? 114 : (hasResults ? 56 : 104))
        .buttonStyle(.plain)
        .accessibilityLabel("\(model.settings.title). Choose images or videos")
    }
}
