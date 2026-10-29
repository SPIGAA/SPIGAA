import SwiftUI
import WidgetKit

private let appGroupID = "group.app.studentportal"
private let snapshotKey = "today_widget_json"

private struct WidgetClass: Decodable {
    let start: String
    let end: String
    let name: String
    let location: String
}

private struct Snapshot: Decodable {
    let title: String?
    let day: String?
    let updated: String?
    let updatedPrefix: String?
    let message: String?
    let emptyText: String?
    let classes: [WidgetClass]?

    static var current: Snapshot? {
        guard let executableURL = Bundle.main.executableURL,
              let groupID = WidgetAppGroupResolver.resolve(prefix: appGroupID, executableURL: executableURL),
              let data = UserDefaults(suiteName: groupID)?.string(forKey: snapshotKey)?.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }
}

private struct TodayEntry: TimelineEntry {
    let date: Date
    let snapshot: Snapshot?
    let visibleClasses: [WidgetClass]
}

private struct TodayProvider: TimelineProvider {
    func placeholder(in context: Context) -> TodayEntry {
        makeEntry(at: .now, snapshot: Snapshot.current)
    }

    func getSnapshot(in context: Context, completion: @escaping (TodayEntry) -> Void) {
        completion(makeEntry(at: .now, snapshot: Snapshot.current))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayEntry>) -> Void) {
        let now = Date.now
        let snapshot = Snapshot.current
        let calendar = Calendar.current
        let boundaries = (snapshot?.classes ?? []).flatMap { item in
            [item.start, item.end].compactMap { time -> Date? in
                let parts = time.split(separator: ":").compactMap { Int($0) }
                guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else {
                    return nil
                }
                return calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: now)
            }
        }
        let futureBoundaries = Set(boundaries.filter { $0 > now }).sorted()
        let entries = ([now] + futureBoundaries).map { makeEntry(at: $0, snapshot: snapshot) }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
            ?? now.addingTimeInterval(24 * 60 * 60)
        completion(Timeline(entries: entries, policy: .after(tomorrow)))
    }

    private func makeEntry(at date: Date, snapshot: Snapshot?) -> TodayEntry {
        let visibleClasses = (snapshot?.classes ?? [])
            .filter { item in
                guard let end = classTime(item.end, on: date) else { return true }
                return end > date
            }
            .prefix(4)
        return TodayEntry(date: date, snapshot: snapshot, visibleClasses: Array(visibleClasses))
    }

    private func classTime(_ time: String, on day: Date) -> Date? {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else {
            return nil
        }
        return Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: day)
    }
}

private struct TodayWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TodayEntry

    private var snapshot: Snapshot? { entry.snapshot }
    private var classes: [WidgetClass] { Array(entry.visibleClasses.prefix(maxRows)) }
    private var maxRows: Int {
        switch family {
        case .systemSmall: 1
        case .systemMedium: 2
        default: 4
        }
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(snapshot?.title ?? "Today's classes")
                    .font(.headline).lineLimit(1)
                Spacer(minLength: 2)
                if family != .systemSmall, let day = snapshot?.day, !day.isEmpty {
                    Text(day).font(.caption).lineLimit(1)
                }
            }

            if snapshot == nil {
                Spacer(minLength: 0)
                Text("Widget data unavailable. Open the app to refresh.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else if let message = snapshot?.message, !message.isEmpty {
                Spacer(minLength: 0)
                Text(message).font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else if classes.isEmpty {
                Spacer(minLength: 0)
                Text(snapshot?.emptyText ?? "No classes today.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                ForEach(Array(classes.enumerated()), id: \.offset) { element in
                    let item = element.element
                    let clock = Self.clock(for: entry.date)
                    let isCurrent = item.start <= clock && clock < item.end
                    HStack(alignment: .top, spacing: 6) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(item.start).lineLimit(1)
                            Text(item.end).lineLimit(1)
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                        .frame(width: 50, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.subheadline.weight(.medium)).lineLimit(1)
                                .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                            if !item.location.isEmpty && family != .systemSmall {
                                Text(item.location).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            if family != .systemSmall, let updated = snapshot?.updated, !updated.isEmpty {
                Text("\(snapshot?.updatedPrefix ?? "Updated") \(updated)")
                    .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)

        if #available(iOS 17.0, *) {
            content.containerBackground(for: .widget) {
                Color(.systemBackground)
            }
        } else {
            content.background(Color(.systemBackground))
        }
    }

    private static func clock(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

@main
struct TodayWidget: Widget {
    let kind = "TodayWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: TodayProvider()) { entry in
            TodayWidgetView(entry: entry)
        }
        .configurationDisplayName("Today's classes")
        .description("See your schedule for today.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
