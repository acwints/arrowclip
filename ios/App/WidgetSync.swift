import ArrowclipCore
import BackgroundTasks
import UIKit
import WidgetKit

/// Keeps the widget on the newest video. An actor, so a sign-out cannot be overwritten by an update it cancelled.
actor WidgetSync {
    static let refreshTask = "com.winteradvisory.arrowclip.views"

    /// Everything that can change what the widget shows.
    struct Source: Equatable {
        let clip: Clip?
        let user: String?
        let isActive: Bool
        let isUploading: Bool
        let isLinkCopied: Bool
    }

    func update(_ source: Source, api: HostedShareAPI) async {
        guard let user = source.user else { return save(nil) }
        guard let clip = source.clip else { return save(WidgetSnapshot()) }
        let link = HostedSharing.receipts(in: clip.folder).last { $0.linked && $0.user == user }
        let old = WidgetSnapshot.read()?.video
        var video = Self.video(clip, link: link?.id, old: old)
        save(WidgetSnapshot(video: video))
        guard let link, link.uploaded, let views = try? await api.views(link.id) else { return }
        video.views = views
        save(WidgetSnapshot(video: video))
    }

    static func video(_ clip: Clip, link: UUID?, old: WidgetSnapshot.Video?) -> WidgetSnapshot.Video {
        let kept = old?.id == clip.id ? old : nil
        return .init(id: clip.id, words: String(clip.info.transcript(edited: clip.details.creator).prefix(160)), seconds: clip.length,
                     date: clip.info.createdAt, link: link, views: link != nil && kept?.link == link ? kept?.views : nil,
                     thumbnail: kept?.thumbnail ?? thumbnail(clip.thumbnail))
    }

    /// Small enough for the Keychain, sharp enough for a widget.
    private static func thumbnail(_ file: URL) -> Data? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 720]
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(UIImage.init(cgImage:)) else { return nil }
        return [0.6, 0.4, 0.2].lazy.compactMap { image.jpegData(compressionQuality: $0) }.first { $0.count <= 40_000 }
    }

    private func save(_ snapshot: WidgetSnapshot?) {
        if !Task.isCancelled, WidgetSnapshot.write(snapshot) { WidgetCenter.shared.reloadAllTimelines() }
    }

    /// Only a shared video's views change while the app is closed.
    func scheduleRefresh() {
        guard WidgetSnapshot.read()?.video?.link != nil else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
        request.earliestBeginDate = .now.addingTimeInterval(3600)
        try? BGTaskScheduler.shared.submit(request)
    }
}
