import Foundation
import WidgetKit

struct VideoEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
    var isReadable = true

    /// The app reloads the widget when anything changes, so only an unreadable snapshot is tried again.
    static func timeline(from now: Date, load: () throws -> WidgetSnapshot?) -> Timeline<VideoEntry> {
        do {
            return Timeline(entries: timeline(try load(), from: now), policy: .never)
        } catch {
            return Timeline(entries: [VideoEntry(date: now, snapshot: nil, isReadable: false)], policy: .after(now.addingTimeInterval(300)))
        }
    }

    /// Today turns into Yesterday, then into a date.
    static func timeline(_ snapshot: WidgetSnapshot?, from now: Date, calendar: Calendar = .current) -> [VideoEntry] {
        var entries = [VideoEntry(date: now, snapshot: snapshot)]
        guard let video = snapshot?.video else { return entries }
        let day = calendar.startOfDay(for: video.date)
        entries += [1, 2].compactMap { calendar.date(byAdding: .day, value: $0, to: day) }.filter { $0 > now }
            .map { VideoEntry(date: $0, snapshot: snapshot) }
        return entries
    }

    func day(of video: WidgetSnapshot.Video, calendar: Calendar = .current) -> String {
        if calendar.isDate(video.date, inSameDayAs: date) { return video.date.formatted(date: .omitted, time: .shortened) }
        if let before = calendar.date(byAdding: .day, value: -1, to: date), calendar.isDate(video.date, inSameDayAs: before) { return "Yesterday" }
        return video.date.formatted(.dateTime.month(.abbreviated).day())
    }
}
