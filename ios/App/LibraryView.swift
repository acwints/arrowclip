import ArrowclipCore
import PhotosUI
import SwiftUI

struct LibraryView: View {
    @Environment(Studio.self) private var studio
    @Environment(\.dismiss) private var dismiss
    @State private var picked: PhotosPickerItem?
    @State private var deleting: Clip?
    @State private var showsAccount = false
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 10)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(studio.clips) { clip in
                        Button { show(clip) } label: { cell(clip) }
                            .buttonStyle(.plain)
                            .contextMenu { Button("Delete", systemImage: "trash", role: .destructive) { deleting = clip } }
                    }
                }
                .padding(16)
            }
            .background(Theme.night)
            .overlay {
                if studio.clips.isEmpty { ContentUnavailableView("No Videos", systemImage: "rectangle.stack") }
            }
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Account", systemImage: "person.crop.circle") { showsAccount = true }
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    PhotosPicker(selection: $picked, matching: .videos, preferredItemEncoding: .current) {
                        Label("Import from Photos", systemImage: "photo.badge.plus")
                    }
                }
            }
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            dismiss()
            Task {
                do {
                    guard let movie = try await item.loadTransferable(type: PickedMovie.self) else { return }
                    await studio.add(movie: movie.url, from: "Photos")
                } catch { studio.problem = error.localizedDescription }
            }
        }
        .sheet(isPresented: $showsAccount) { AccountView() }
        .confirmationDialog("Delete This Video?", isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { clip in
            DeleteButtons(clip: clip)
        }
        .problemAlert(studio, isActive: !showsAccount)
    }

    private func show(_ clip: Clip) {
        dismiss()
        studio.open = clip
    }

    private func cell(_ clip: Clip) -> some View {
        Theme.nightRaised
            .aspectRatio(9 / 16, contentMode: .fit)
            .overlay {
                if let image = UIImage(contentsOfFile: clip.thumbnail.path) { Image(uiImage: image).resizable().scaledToFill() }
            }
            .overlay(alignment: .bottomLeading) {
                Text(clock(clip.length))
                    .font(.system(.caption, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(7)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
            .accessibilityElement()
            .accessibilityLabel("Video from \(clip.info.createdAt.formatted(date: .abbreviated, time: .shortened)), \(clock(clip.length))")
            .accessibilityAddTraits(.isButton)
    }
}

/// Deleting a video here leaves its link working unless the person turns that off too.
struct DeleteButtons: View {
    let clip: Clip
    var done: () -> Void = {}
    @Environment(Studio.self) private var studio

    var body: some View {
        if studio.hasLink(clip) {
            Button("Delete Video And Link", role: .destructive) {
                Task {
                    await studio.deleteWithLink(clip)
                    if !studio.clips.contains(where: { $0.id == clip.id }) { done() }
                }
            }
            if studio.sharing.progress[clip.id] == nil {
                Button("Delete Video Only", role: .destructive) { studio.delete(clip); done() }
            }
        } else {
            Button("Delete Video", role: .destructive) { studio.delete(clip); done() }
        }
    }
}
