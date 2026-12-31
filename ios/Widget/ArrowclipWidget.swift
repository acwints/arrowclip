import AppIntents
import SwiftUI
import WidgetKit

@main
struct ArrowclipWidgets: WidgetBundle {
    var body: some Widget {
        LatestVideoWidget()
        CameraControl()
        ScreenControl()
    }
}

struct LatestVideoWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LatestVideo", provider: Provider()) { VideoWidgetView(entry: $0) }
            .configurationDisplayName("Latest Video")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular])
            .contentMarginsDisabled()
    }
}

struct CameraControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "RecordCamera") {
            ControlWidgetButton(action: RecordIntent(.camera)) { Label("Record Camera", systemImage: "video.fill") }
        }
        .displayName("Record Camera")
    }
}

struct ScreenControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "RecordScreen") {
            ControlWidgetButton(action: RecordIntent(.screen)) { Label("Record Screen", systemImage: "iphone.gen3") }
        }
        .displayName("Record Screen")
    }
}

private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> VideoEntry { VideoEntry(date: .now, snapshot: .sample) }
    func getSnapshot(in context: Context, completion: @escaping (VideoEntry) -> Void) {
        completion(VideoEntry(date: .now, snapshot: context.isPreview ? .sample : .read()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<VideoEntry>) -> Void) {
        // The app reloads this when anything changes. Only the day's name changes by itself.
        completion(Timeline(entries: VideoEntry.timeline(.read(), from: .now), policy: .never))
    }
}
