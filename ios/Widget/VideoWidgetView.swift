import AppIntents
import SwiftUI
import WidgetKit

extension WidgetSnapshot {
    /// For the widget gallery only.
    static var sample: WidgetSnapshot {
        WidgetSnapshot(video: .init(id: "", words: "Three things I learned shipping my first app.", seconds: 42, date: .now, link: UUID(), views: 128,
                                    thumbnail: UIImage(named: "Sample")?.jpegData(compressionQuality: 0.8)))
    }
}

struct VideoWidgetView: View {
    let entry: VideoEntry
    @Environment(\.widgetFamily) private var family

    private var video: WidgetSnapshot.Video? { entry.snapshot?.video }

    var body: some View {
        content
            .containerBackground(for: .widget) { entry.snapshot == nil ? Theme.record : Theme.night }
            .widgetURL(video.map { WidgetSnapshot.url(for: $0.id) })
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCircular:
            Button(intent: RecordIntent(.camera)) {
                ZStack {
                    AccessoryWidgetBackground()
                    RecordDot(size: 34)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Record")
        case .accessoryRectangular: LockScreenVideo(entry: entry)
        default:
            if let video {
                if family == .systemMedium { MediumVideo(video: video, day: entry.day(of: video)) } else { SmallVideo(video: video, day: entry.day(of: video)) }
            } else if entry.snapshot == nil {
                Blank(title: entry.isReadable ? "Sign In" : "Open Arrowclip")
            } else {
                let layout = family == .systemMedium ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
                layout {
                    RecordButton(mode: .camera)
                    RecordButton(mode: .screen)
                }
                .padding(12)
            }
        }
    }
}

private struct SmallVideo: View {
    let video: WidgetSnapshot.Video
    let day: String

    var body: some View {
        VideoImage(data: video.thumbnail, fades: true)
            .overlay(alignment: .bottom) {
                HStack(alignment: .bottom, spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        if video.link != nil {
                            LinkStatus(video: video).font(Theme.display(20))
                        } else if !video.words.isEmpty {
                            Text(video.words).font(Theme.display(15)).lineLimit(2).minimumScaleFactor(1).privacySensitive()
                        }
                        Text("\(day) · \(clock(video.seconds))").font(Theme.body(12, weight: .medium)).opacity(0.8)
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                    Button(intent: RecordIntent(.camera)) { RecordDot(size: 38).contentShape(Circle()) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Record")
                }
                .padding(14)
            }
            .foregroundStyle(Theme.onNight)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

private struct MediumVideo: View {
    let video: WidgetSnapshot.Video
    let day: String

    var body: some View {
        HStack(spacing: 14) {
            VideoImage(data: video.thumbnail).aspectRatio(0.74, contentMode: .fit)
            VStack(alignment: .leading, spacing: 3) {
                LinkStatus(video: video).font(Theme.display(24))
                if !video.words.isEmpty {
                    Text(video.words).font(video.link == nil ? Theme.display(17) : Theme.body(14, weight: .medium)).lineLimit(2).minimumScaleFactor(1).privacySensitive()
                }
                Text("\(day) · \(clock(video.seconds))").font(Theme.body(12, weight: .medium)).opacity(0.7)
                Spacer(minLength: 4)
                HStack(spacing: 8) {
                    RecordButton(mode: .camera)
                    RecordButton(mode: .screen)
                }
                .frame(height: 38)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 14)
            .padding(.trailing, 14)
        }
        .foregroundStyle(Theme.onNight)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

private struct LockScreenVideo: View {
    let entry: VideoEntry

    var body: some View {
        if let video = entry.snapshot?.video {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    LinkStatus(video: video)
                    if video.link == nil { Label(entry.day(of: video), systemImage: "video.fill") }
                }
                .font(.headline).widgetAccentable()
                Text(video.words.isEmpty ? clock(video.seconds) : video.words).font(.subheadline).lineLimit(2).minimumScaleFactor(1).privacySensitive()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Group {
                if !entry.isReadable {
                    Label("Open Arrowclip", systemImage: "video.fill")
                } else if entry.snapshot == nil {
                    Label("Sign In", systemImage: "person.crop.circle")
                } else {
                    Label("Record", systemImage: "record.circle")
                }
            }
            .font(.headline).widgetAccentable()
        }
    }
}

/// Views once someone watched, else that the link is on. Nothing for a video that was never shared.
private struct LinkStatus: View {
    let video: WidgetSnapshot.Video

    var body: some View {
        if video.link != nil {
            if let views = video.views, views > 0 {
                Text("\(views.formatted(.number.notation(.compactName))) \(views == 1 ? "View" : "Views")")
            } else {
                Text("Shared")
            }
        }
    }
}

private struct VideoImage: View {
    let data: Data?
    var fades = false

    var body: some View {
        Color.white.opacity(0.06)
            .overlay {
                if let data, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().widgetAccentedRenderingMode(.fullColor).scaledToFill()
                } else {
                    Image(systemName: "video.fill").font(.system(size: 30)).opacity(0.3)
                }
            }
            .clipped()
            // A mask, not a dark overlay: tinted and clear widgets would draw the overlay white.
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0.45), .init(color: .black.opacity(fades ? 0.15 : 1), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .privacySensitive()
            .accessibilityElement()
            .accessibilityLabel("Latest Video")
    }
}

/// The app's shutter button.
private struct RecordDot: View {
    let size: CGFloat

    var body: some View {
        Circle().fill(Theme.coral).padding(size * 0.12).widgetAccentable()
            .overlay { Circle().strokeBorder(Theme.onNight, lineWidth: size * 0.06) }
            .frame(width: size, height: size)
    }
}

private struct RecordButton: View {
    let mode: RecordMode

    var body: some View {
        Button(intent: RecordIntent(mode)) {
            HStack(spacing: 6) {
                Image(systemName: mode == .camera ? "video.fill" : "iphone.gen3").foregroundStyle(Theme.coral).widgetAccentable()
                Text(mode.rawValue).foregroundStyle(Theme.onNight)
            }
            .font(Theme.body(14, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Record \(mode.rawValue)")
    }
}

private struct Blank: View {
    let title: String

    var body: some View {
        VStack(spacing: 6) {
            Mark(size: 72)
            Text(title).font(Theme.display(17))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
