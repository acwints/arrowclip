import AVFoundation
import ArrowclipCore
import Foundation

/// The version of a recording people paste and share: captions, background and trim applied.
/// The recorder writes it live next to the clean original, so it is ready when recording stops.
/// Later edits replace it.
@MainActor
enum RenderedClip {
    struct Recipe: Codable, Equatable, Sendable {
        var edit: CreatorEdit
        var trimStart: Double?
        var trimEnd: Double?

        init(info: RecordingInfo, details: RecordingLibraryDetails) {
            edit = details.creator ?? info.originalEdit
            if let start = details.trimStart, let end = details.trimEnd, start.isFinite, end.isFinite, start >= 0, start < end {
                trimStart = start
                trimEnd = end
            }
        }

        var needsRender: Bool { edit.needsRender || trimStart != nil }
    }

    /// Small enough to paste into chat apps; exports use the full-quality original.
    #if os(iOS)
    /// Camera video is posted as is, so it keeps more detail than a pasted screen recording.
    nonisolated static let bitRate = 8_000_000
    #else
    nonisolated static let bitRate = 2_000_000
    #endif
    private static var running: [String: (recipe: Recipe, task: Task<URL, Error>)] = [:]

    /// Records that the copy already on disk matches the recording's current edits.
    static func markCurrent(in folder: URL, recipe: Recipe) throws {
        try RecordingStore.encoder.encode(recipe).write(to: recipeURL(folder), options: .atomic)
    }

    /// The file to paste right now, or nil when it has to be rendered first.
    static func ready(in folder: URL, recipe: Recipe) -> URL? {
        let copy = folder.appendingPathComponent(RecordingStore.copyName)
        if FileManager.default.fileExists(atPath: copy.path),
           let data = try? Data(contentsOf: recipeURL(folder)),
           (try? RecordingStore.decoder.decode(Recipe.self, from: data)) == recipe {
            return copy
        }
        return recipe.needsRender ? nil : folder.appendingPathComponent(RecordingStore.videoName)
    }

    static func file(in folder: URL, info: RecordingInfo, details: RecordingLibraryDetails) async throws -> URL {
        let recipe = Recipe(info: info, details: details)
        let key = folder.lastPathComponent
        while let current = running[key] {
            if current.recipe == recipe { return try await current.task.value }
            current.task.cancel()
            _ = try? await current.task.value
            // Its owner clears the entry; let it run before looking again.
            if running[key]?.task == current.task { running[key] = nil }
        }
        if let file = ready(in: folder, recipe: recipe) { return file }

        let task = Task { () throws -> URL in
            let source = folder.appendingPathComponent(RecordingStore.videoName)
            let copy = folder.appendingPathComponent(RecordingStore.copyName)
            try? FileManager.default.removeItem(at: recipeURL(folder))
            var trim: ClosedRange<Double>?
            if let start = recipe.trimStart, let end = recipe.trimEnd {
                let duration = try await AVURLAsset(url: source).load(.duration).seconds
                if start < min(end, duration) { trim = start...min(end, duration) }
            }
            try await ClipExport.export(source: source, to: copy, trim: trim, creator: recipe.edit, bitRate: bitRate)
            try markCurrent(in: folder, recipe: recipe)
            return copy
        }
        running[key] = (recipe, task)
        defer { if running[key]?.task == task { running[key] = nil } }
        return try await task.value
    }

    private static func recipeURL(_ folder: URL) -> URL {
        folder.appendingPathComponent(RecordingStore.copyRecipeName)
    }
}
