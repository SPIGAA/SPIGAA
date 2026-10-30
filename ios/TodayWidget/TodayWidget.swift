import SwiftUI
import WidgetKit

private let appGroupID = "group.app.studentportal"
private let snapshotKey = "today_widget_json"
private let nextClassSnapshotKey = "next_class_widget_json"
private let nextClassGreen = Color(red: 60.0 / 255.0, green: 181.0 / 255.0, blue: 86.0 / 255.0)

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

private struct NextClassDay: Decodable {
    let weekday: Int
    let classes: [WidgetClass]
}

private struct NextClassSnapshot: Decodable {
    let loggedIn: Bool?
    let offline: Bool?
    let updatedAt: Int64?
    let days: [NextClassDay]?

    static var current: NextClassSnapshot? {
        guard let executableURL = Bundle.main.executableURL,
              let groupID = WidgetAppGroupResolver.resolve(prefix: appGroupID, executableURL: executableURL),
              let data = UserDefaults(suiteName: groupID)?.string(forKey: nextClassSnapshotKey)?.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(NextClassSnapshot.self, from: data)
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
                    .unredacted()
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

private struct NextClassContent {
    let label: String
    let dayLabel: String
    let time: String
    let detail: String
    let name: String
    let location: String
    let message: String?
    let offlineNote: String?
}

private struct NextClassEntry: TimelineEntry {
    let date: Date
    let content: NextClassContent
}

private struct NextClassProvider: TimelineProvider {
    func placeholder(in context: Context) -> NextClassEntry {
        makeEntry(at: .now, snapshot: NextClassSnapshot.current)
    }

    func getSnapshot(in context: Context, completion: @escaping (NextClassEntry) -> Void) {
        completion(makeEntry(at: .now, snapshot: NextClassSnapshot.current))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NextClassEntry>) -> Void) {
        let now = Date.now
        let calendar = Calendar.current
        let snapshot = NextClassSnapshot.current
        var dates: Set<Date> = [now]

        // Re-render on every class boundary and midnight for the coming week.
        // This keeps “now / next / tomorrow” correct without starting Flutter.
        for offset in 0...7 {
            guard let day = calendar.date(
                byAdding: .day,
                value: offset,
                to: calendar.startOfDay(for: now)
            ) else { continue }

            if offset > 0 {
                dates.insert(day)
            }
            let weekday = calendar.component(.weekday, from: day)
            let classes = (snapshot?.days ?? [])
                .filter { $0.weekday == weekday }
                .flatMap(\.classes)
            for item in classes {
                for time in [item.start, item.end] {
                    if let boundary = classTime(time, on: day, calendar: calendar), boundary > now {
                        dates.insert(boundary)
                    }
                }
            }
        }

        let entries = dates.sorted().map { makeEntry(at: $0, snapshot: snapshot) }
        let refreshDate = calendar.date(
            byAdding: .day,
            value: 8,
            to: calendar.startOfDay(for: now)
        ) ?? now.addingTimeInterval(8 * 24 * 60 * 60)
        completion(Timeline(entries: entries, policy: .after(refreshDate)))
    }

    private func makeEntry(at date: Date, snapshot: NextClassSnapshot?) -> NextClassEntry {
        NextClassEntry(date: date, content: selectContent(snapshot: snapshot, at: date))
    }

    private func selectContent(snapshot: NextClassSnapshot?, at date: Date) -> NextClassContent {
        let portuguese = Locale.current.languageCode == "pt"
        let offlineNote = snapshot.flatMap { item -> String? in
            guard item.offline == true, let updatedAt = item.updatedAt, updatedAt > 0 else { return nil }
            let formatter = DateFormatter()
            formatter.locale = Locale.current
            formatter.dateFormat = "HH:mm"
            let updated = formatter.string(from: Date(timeIntervalSince1970: Double(updatedAt) / 1000))
            return portuguese ? "Atualizado às \(updated)" : "Updated at \(updated)"
        }

        guard let snapshot else {
            return NextClassContent(
                label: "",
                dayLabel: "",
                time: "",
                detail: "",
                name: "",
                location: "",
                message: portuguese
                    ? "Abra o app para sincronizar suas aulas"
                    : "Open the app to sync your classes",
                offlineNote: nil
            )
        }
        guard snapshot.loggedIn == true else {
            return NextClassContent(
                label: "",
                dayLabel: "",
                time: "",
                detail: "",
                name: "",
                location: "",
                message: portuguese
                    ? "Entre no app para ver sua próxima aula"
                    : "Log in to see your next class",
                offlineNote: nil
            )
        }

        let calendar = Calendar.current
        let currentMinute = calendar.component(.hour, from: date) * 60
            + calendar.component(.minute, from: date)
        let weekday = calendar.component(.weekday, from: date)
        let today = classes(for: weekday, in: snapshot)

        if let current = today.first(where: {
            guard let start = minuteOfDay($0.start), let end = minuteOfDay($0.end) else { return false }
            return start <= currentMinute && currentMinute < end
        }) {
            return classContent(
                current,
                label: portuguese ? "AULA AGORA" : "IN CLASS NOW",
                dayLabel: portuguese ? "HOJE" : "TODAY",
                time: current.end,
                offlineNote: offlineNote
            )
        }

        if let next = today.first(where: {
            guard let start = minuteOfDay($0.start) else { return false }
            return start > currentMinute
        }) {
            return classContent(
                next,
                label: portuguese ? "PRÓXIMA AULA" : "NEXT CLASS",
                dayLabel: portuguese ? "HOJE" : "TODAY",
                time: next.start,
                offlineNote: offlineNote
            )
        }

        let tomorrow = calendar.date(byAdding: .day, value: 1, to: date) ?? date
        if let nextDay = classes(for: calendar.component(.weekday, from: tomorrow), in: snapshot).first {
            return classContent(
                nextDay,
                label: portuguese ? "AMANHÃ" : "TOMORROW",
                dayLabel: portuguese ? "AMANHÃ" : "TOMORROW",
                time: nextDay.start,
                offlineNote: offlineNote
            )
        }

        return NextClassContent(
            label: "",
            dayLabel: "",
            time: "",
            detail: "",
            name: "",
            location: "",
            message: portuguese ? "SEM AULA HOJE" : "NO CLASS TODAY",
            offlineNote: offlineNote
        )
    }

    private func classContent(
        _ item: WidgetClass,
        label: String,
        dayLabel: String,
        time: String,
        offlineNote: String?
    ) -> NextClassContent {
        let detail: String
        if !item.name.isEmpty && !item.location.isEmpty {
            detail = "\(item.name) · \(item.location)"
        } else {
            detail = item.name.isEmpty ? item.location : item.name
        }
        return NextClassContent(
            label: label,
            dayLabel: dayLabel,
            time: time,
            detail: detail,
            name: item.name,
            location: item.location,
            message: nil,
            offlineNote: offlineNote
        )
    }

    private func classes(for weekday: Int, in snapshot: NextClassSnapshot) -> [WidgetClass] {
        (snapshot.days ?? [])
            .filter { $0.weekday == weekday }
            .flatMap(\.classes)
            .filter {
                guard let start = minuteOfDay($0.start), let end = minuteOfDay($0.end) else { return false }
                return end > start
            }
            .sorted { (minuteOfDay($0.start) ?? 0) < (minuteOfDay($1.start) ?? 0) }
    }

    private func minuteOfDay(_ time: String) -> Int? {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else { return nil }
        return parts[0] * 60 + parts[1]
    }

    private func classTime(_ time: String, on day: Date, calendar: Calendar) -> Date? {
        guard let minute = minuteOfDay(time) else { return nil }
        return calendar.date(
            bySettingHour: minute / 60,
            minute: minute % 60,
            second: 0,
            of: day
        )
    }
}

private struct NextClassWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NextClassEntry

    private var isCompact: Bool { family == .systemSmall }
    private var isLockScreenRectangular: Bool {
        if #available(iOSApplicationExtension 16.0, *) {
            return family == .accessoryRectangular
        }
        return false
    }
    private var mainTimeSize: CGFloat { family == .systemLarge ? 68 : 62 }

    private var lockScreenContent: some View {
        Group {
            if let message = entry.content.message {
                Text(message)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(3)
                    .minimumScaleFactor(0.75)
                    .unredacted()
            } else {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.content.dayLabel)
                            .font(.system(size: 9, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text(entry.content.time)
                            .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.content.name)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)
                        if !entry.content.location.isEmpty {
                            Text(entry.content.location)
                                .font(.system(size: 10, weight: .regular))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black.opacity(0.78))
        }
    }

    var body: some View {
        let content = Group {
            if isLockScreenRectangular {
                lockScreenContent
            } else if let message = entry.content.message {
                VStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Text(message)
                        .font(.system(size: isCompact ? 15 : 22, weight: .black))
                        .multilineTextAlignment(isCompact ? .center : .leading)
                        .lineLimit(3)
                        .minimumScaleFactor(0.75)
                        .unredacted()
                    if let note = entry.content.offlineNote {
                        Text(note).font(.system(size: 9)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: isCompact ? .center : .leading)
            } else if isCompact {
                VStack(spacing: 2) {
                    Spacer(minLength: 0)
                    Text(entry.content.time)
                        .font(.custom("ArchivoBlack-Regular", size: 46))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    if !entry.content.name.isEmpty {
                        Text(entry.content.name)
                            .font(.system(size: 15, weight: .black))
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                    }
                    if !entry.content.location.isEmpty {
                        Text(entry.content.location)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    if let note = entry.content.offlineNote {
                        Text(note).font(.system(size: 9)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Text(family == .systemMedium ? entry.content.dayLabel : entry.content.label)
                        .font(.system(
                            size: family == .systemMedium ? 14 : 12,
                            weight: .black
                        ))
                        .tracking(1.2)
                        .lineLimit(1)
                    Spacer(minLength: 5)
                    Text(entry.content.time)
                        .font(.custom("ArchivoBlack-Regular", size: mainTimeSize))
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                    Spacer(minLength: 5)
                    Text(entry.content.detail)
                        .font(.system(size: 14, weight: .black))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let note = entry.content.offlineNote {
                        Text(note)
                            .font(.system(size: 10))
                            .padding(.top, 3)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(
            isLockScreenRectangular
                ? Color.white
                : Color(red: 11.0 / 255.0, green: 11.0 / 255.0, blue: 12.0 / 255.0)
        )
        .padding(isLockScreenRectangular ? 0 : (isCompact ? 8 : 10))
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        if #available(iOS 17.0, *) {
            content.containerBackground(for: .widget) {
                isLockScreenRectangular ? Color.clear : nextClassGreen
            }
        } else {
            content.background(isLockScreenRectangular ? Color.clear : nextClassGreen)
        }
    }
}

struct NextClassWidget: Widget {
    let kind = "NextClassWidget"

    private var supportedFamilies: [WidgetFamily] {
        if #available(iOSApplicationExtension 16.0, *) {
            return [.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular]
        }
        return [.systemSmall, .systemMedium, .systemLarge]
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NextClassProvider()) { entry in
            NextClassWidgetView(entry: entry)
        }
        .configurationDisplayName("Next class")
        .description("See your current or next class at a glance.")
        .supportedFamilies(supportedFamilies)
    }
}

@main
struct StudentPortalWidgetBundle: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        NextClassWidget()
    }
}
