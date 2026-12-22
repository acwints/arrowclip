// Hallmark · app · Arrowclip Ink · Mac Library and recording detail
// The web workspace's poster grid opens a full-width player, with editing in a trailing inspector.
import AVKit
import ArrowclipCore
import SwiftUI

private typealias Theme = ArrowclipTheme

struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var sharing: HostedSharing
    let record: () -> Void
    @State private var query = ""
    @State private var filter = Filter.all
    @State private var lastOpened: URL?
    @State private var renameTarget: LibraryClip?
    @State private var name = ""
    @FocusState private var searching: Bool
    @FocusState private var focusedClip: URL?

    private enum Filter: String, CaseIterable { case all = "All", kept = "Kept" }

    private var results: [LibraryClip] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.clips.filter { clip in
            switch filter {
            case .kept where !clip.details.isKept: return false
            default: return clip.matches(term)
            }
        }
    }

    var body: some View {
        Group {
            if let clip = model.selected {
                detail(clip)
            } else {
                browser
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.ink)
        .background(Theme.paper)
        .tint(Theme.signalText)
        .onChange(of: model.selection) { _, _ in searching = false }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                if model.selection != nil {
                    HStack(spacing: 10) {
                        Button { closeClip() } label: { Label("Recordings", systemImage: "chevron.left") }
                            .labelStyle(.titleAndIcon)
                            .keyboardShortcut("[")
                        if model.draft == nil {
                            let clips = results
                            if let index = clips.firstIndex(where: { $0.id == model.selection }) {
                                Button { model.selection = clips[index - 1].id } label: { Image(systemName: "chevron.up") }
                                    .disabled(index == 0).keyboardShortcut(.upArrow, modifiers: [.option])
                                    .help("Previous recording")
                                Button { model.selection = clips[index + 1].id } label: { Image(systemName: "chevron.down") }
                                    .disabled(index + 1 == clips.count).keyboardShortcut(.downArrow, modifiers: [.option])
                                    .help("Next recording")
                            }
                        }
                    }
                    .disabled(model.isBusy)
                } else {
                    HStack(spacing: 7) {
                        ArrowclipMarkBadge().frame(width: 26, height: 26)
                        Text("Arrowclip").font(Theme.display(19)).tracking(-0.5)
                    }
                }
            }
            .withoutToolbarGlass()
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                ToolbarSpacer(.flexible, placement: .primaryAction)
            }
            #endif
            ToolbarItem(placement: .primaryAction) {
                if let clip = model.selected {
                    actions(clip)
                } else {
                    search
                }
            }
            .withoutToolbarGlass()
        }
        .alert("Rename Recording", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } }),
               presenting: renameTarget) { target in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { model.rename(name, clip: target) }
        }
        .alert("Recording", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    private var search: some View {
        HStack(spacing: 8) {
            Button { searching = true } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.plain).keyboardShortcut("f").help("Search recordings (⌘F)")
            TextField("Search recordings", text: $query)
                .textFieldStyle(.plain)
                .focused($searching)
                .onSubmit { if let first = results.first { model.selection = first.id } }
                .onExitCommand { query = ""; searching = false }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).help("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .frame(width: 244, height: 32)
        .background(Theme.recess, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).stroke(searching ? Theme.ink : Theme.rule))
    }

    private var browser: some View {
        let clips = results
        return VStack(spacing: 0) {
            HStack(spacing: 18) {
                Text("Recordings").font(Theme.display(27)).tracking(-0.5)
                HStack(spacing: 2) {
                    ForEach(Filter.allCases, id: \.self) { tab in
                        Button {
                            filter = tab
                        } label: {
                            Text(tab.rawValue).font(Theme.body(13, weight: .semibold))
                                .foregroundStyle(tab == filter ? Theme.ink : Theme.muted)
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .background(tab == filter ? Theme.recess : .clear,
                                            in: RoundedRectangle(cornerRadius: Theme.controlRadius))
                                .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(tab == filter ? .isSelected : [])
                        .buttonStyle(.plain)
                    }
                }
                Spacer()
                Button(action: record) {
                    HStack(spacing: 8) {
                        Image(systemName: "record.circle").foregroundStyle(Theme.coral)
                        Text("Record")
                    }
                }
                .buttonStyle(ArrowclipActionStyle())
                .keyboardShortcut("n").help("Record (⌘N)")
            }
            .padding(.horizontal, 28).padding(.vertical, 20)
            if clips.isEmpty {
                if !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ContentUnavailableView(filter == .kept ? "No Kept Recordings" : "No Recordings", systemImage: "film")
                }
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 237), spacing: 20)], alignment: .leading, spacing: 24) {
                            ForEach(clips) { clip in
                                Button { model.selection = clip.id } label: { LibraryPoster(clip: clip) }
                                    .buttonStyle(.plain)
                                    .focusable()
                                    .focused($focusedClip, equals: clip.id)
                                    .onKeyPress(.return) { model.selection = clip.id; return .handled }
                                    .contextMenu {
                                        Button("Open") { model.selection = clip.id }
                                        clipMenu(clip)
                                    }
                                    .id(clip.id)
                            }
                        }
                        .padding(.horizontal, 28).padding(.bottom, 28)
                    }
                    .onAppear {
                        if let lastOpened, clips.contains(where: { $0.id == lastOpened }) {
                            scroll.scrollTo(lastOpened)
                            focusedClip = lastOpened
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 1420, maxHeight: .infinity, alignment: .top)
    }

    private func closeClip() {
        guard !model.isBusy else { return }
        lastOpened = model.selection
        model.selection = nil
    }

    @ViewBuilder private func clipMenu(_ clip: LibraryClip) -> some View {
        Button(clip.details.isKept ? "Unkeep" : "Keep", systemImage: clip.details.isKept ? "pin.slash" : "pin") {
            model.toggleKeep(clip)
        }
        Button("Rename…", systemImage: "pencil") {
            name = clip.title
            renameTarget = clip
        }
        if !clip.transcript.isEmpty {
            Button("Copy Transcript", systemImage: "text.alignleft") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(clip.transcript, forType: .string)
            }
        }
        Divider()
        Button("Show Original in Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([clip.video])
        }
    }

    @ViewBuilder private func actions(_ clip: LibraryClip) -> some View {
        if let work = model.work {
            HStack { ProgressView().controlSize(.small); Text(work) }
        } else if model.draft != nil {
            EmptyView()
        } else {
            HStack(spacing: 12) {
                Button("Trim", systemImage: "scissors", action: model.beginTrim)
                    .keyboardShortcut("t").help("Trim (⌘T)")
                Button("Edit", systemImage: "pencil", action: model.beginEditing)
                    .help("Edit captions and background")
                Button(model.copied ? "Copied" : "Copy File", systemImage: model.copied ? "checkmark" : "doc.on.doc",
                       action: model.copySelection)
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .help("Copy video file (⇧⌘C)")
                Button("Export", systemImage: "square.and.arrow.down", action: model.export)
                    .keyboardShortcut("e").help("Export MP4 (⌘E)")
            }
            .labelStyle(.titleAndIcon)
            .disabled(model.isBusy || model.duration == nil)
        }
    }

    private func detail(_ clip: LibraryClip) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(clip.title).font(Theme.display(23)).tracking(-0.4).lineLimit(1).truncationMode(.middle)
                            .help(clip.title)
                            .onTapGesture(count: 2) {
                                guard !model.isBusy else { return }
                                name = clip.title
                                renameTarget = clip
                            }
                        HStack(spacing: 6) {
                            Text(clip.info.createdAt.formatted(date: .abbreviated, time: .shortened))
                            if let progress = sharing.progress[clip.id.lastPathComponent] {
                                Text("· Uploading \(Int(progress * 100))%").monospacedDigit()
                            }
                        }
                        .font(Theme.body(13)).foregroundStyle(Theme.muted)
                    }
                    Spacer(minLength: 0)
                    if model.draft == nil {
                        Button { model.toggleKeep(clip) } label: {
                            Image(systemName: clip.details.isKept ? "pin.fill" : "pin")
                                .foregroundStyle(clip.details.isKept ? Theme.signalText : Theme.ink)
                                .frame(width: 32, height: 36).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help(clip.details.isKept ? "Unkeep" : "Keep")
                        Menu {
                            clipMenu(clip)
                            if model.hasTrim { Button("Reset Trim", action: model.resetTrim) }
                            if !clip.creator.cues.isEmpty {
                                Divider()
                                Button("Export SRT…") { model.exportCaptions(webVTT: false) }
                                Button("Export WebVTT…") { model.exportCaptions(webVTT: true) }
                            }
                        } label: { Image(systemName: "ellipsis.circle").frame(width: 32, height: 36) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(Theme.ink).help("More actions")
                        Button(model.linkCopied ? "Link Copied" : "Copy Link", systemImage: model.linkCopied ? "checkmark" : "link",
                               action: model.shareSelection)
                            .buttonStyle(ArrowclipActionStyle()).disabled(model.duration == nil || model.linking)
                            .keyboardShortcut("l").help("Copy Link (⌘L)")
                    }
                }
                .disabled(model.isBusy)
                if model.playbackError {
                    ContentUnavailableView {
                        Label("Couldn’t open recording", systemImage: "film")
                    } actions: { Button("Try Again", action: model.loadSelection) }
                } else if let duration = model.duration {
                    LibraryPlayback(model: model, range: model.trim(for: clip.details) ?? 0...duration)
                        .id(clip.id)
                } else {
                    RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.recess)
                        .overlay(ProgressView().controlSize(.small))
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 16).padding(.bottom, 12)
            if let draft = model.inspectorDraft, let duration = model.duration {
                Divider()
                CreatorInspector(edit: draft, original: clip.original, duration: duration, player: model.player,
                                 preview: model.preview, finish: model.finishEditing)
                    .frame(width: 338)
                    .background(Theme.recess)
            }
        }
        .onExitCommand { closeClip() }
    }
}

extension LibraryModel {
    // SwiftUI can read the inspector's controls while removing them after Save or Cancel.
    var inspectorDraft: Binding<CreatorEdit>? {
        guard let current = draft, let clipID = selection else { return nil }
        return Binding(get: { self.draft ?? current }, set: { value in
            if self.selection == clipID, self.draft != nil { self.draft = value }
        })
    }
}

private struct LibraryPoster: View {
    let clip: LibraryClip
    @State private var image: CGImage?
    @State private var hovering = false
    private static let cache: NSCache<NSURL, CGImage> = {
        let cache = NSCache<NSURL, CGImage>()
        cache.totalCostLimit = 40 * 1024 * 1024
        return cache
    }()

    private var posterTime: Double {
        (clip.details.trimStart ?? 0) + min(1, clip.length / 2)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Theme.night.aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                    } else { Image(systemName: "film").foregroundStyle(Theme.onNight) }
                }
                .overlay(alignment: .bottomTrailing) {
                    Text(PlaybackClock.string(clip.length))
                        .font(Theme.body(12, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(Theme.onNight).padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Theme.night.opacity(0.84), in: RoundedRectangle(cornerRadius: 6))
                        .padding(8)
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(hovering ? Theme.ink : Theme.outline))
            HStack(spacing: 6) {
                Text(clip.title).font(Theme.body(15, weight: .semibold)).lineLimit(1)
                if clip.details.isKept {
                    Image(systemName: "pin.fill").foregroundStyle(Theme.signalText).accessibilityLabel("Kept")
                }
            }
            Text(clip.info.createdAt.formatted(date: .abbreviated, time: .shortened))
                .font(Theme.body(13)).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .task(id: posterTime) {
            let key = clip.video.appendingPathComponent(String(posterTime)) as NSURL
            if let cached = Self.cache.object(forKey: key) { image = cached; return }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: clip.video))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 780, height: 440)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            guard let poster = try? await generator.image(at: CMTime(seconds: posterTime, preferredTimescale: 600)).image,
                  !Task.isCancelled else { return }
            Self.cache.setObject(poster, forKey: key, cost: poster.bytesPerRow * poster.height)
            image = poster
        }
    }
}

private extension ToolbarContent {
    @ToolbarContentBuilder func withoutToolbarGlass() -> some ToolbarContent {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            self.sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
