import SwiftUI
import WidgetKit

/// The wall screen of the Office, on the home screen. It shows what the app
/// saw last and never contacts the computer itself.
@main
struct CountsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetCountsStore.widgetKind, provider: CountsProvider()) { entry in
            CountsWidgetView(entry: entry)
                .containerBackground(CountsWidgetView.screen, for: .widget)
        }
        .configurationDisplayName("Work board")
        .description("How many tasks are being worked on, stuck and waiting for you.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct CountsEntry: TimelineEntry {
    var date: Date
    var counts: WidgetCounts?
}

struct CountsProvider: TimelineProvider {
    func placeholder(in context: Context) -> CountsEntry {
        CountsEntry(date: Date(), counts: Self.example)
    }

    func getSnapshot(in context: Context, completion: @escaping (CountsEntry) -> Void) {
        let counts = WidgetCountsStore().load() ?? (context.isPreview ? Self.example : nil)
        completion(CountsEntry(date: Date(), counts: counts))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CountsEntry>) -> Void) {
        let now = Date()
        let counts = WidgetCountsStore().load()
        let entries = ([now] + WidgetCounts.changes(after: now)).map { CountsEntry(date: $0, counts: counts) }
        completion(Timeline(entries: entries, policy: .never))
    }

    private static var example: WidgetCounts {
        WidgetCounts(working: 3, stuck: 1, forYou: 1, ready: 2, date: Date())
    }
}

struct CountsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CountsEntry

    static let screen = Color(rgb: 0x0A1730)
    private static let quiet = Color(rgb: 0x8FA3C4)
    private static let text = Color(rgb: 0xDCE7F8)

    private struct Count: Identifiable {
        var label: String
        var value: Int
        var color: UInt32
        var id: String { label }
    }

    var body: some View {
        if let counts = entry.counts {
            let all = [
                Count(label: "Working", value: counts.working, color: 0x5BE39A),
                Count(label: "Stuck", value: counts.stuck, color: 0xFFB057),
                Count(label: "For you", value: counts.forYou, color: 0xC2A6FF),
                Count(label: "Ready", value: counts.ready, color: 0x86BDFF),
            ]
            VStack(alignment: .leading, spacing: 6) {
                if family == .systemSmall {
                    HStack(alignment: .top) {
                        number(all[0])
                        number(all[1])
                    }
                    HStack(alignment: .top) {
                        number(all[2])
                        cap(isStuck: counts.stuck > 0)
                    }
                } else {
                    HStack(alignment: .center) {
                        ForEach(all) { number($0) }
                        cap(isStuck: counts.stuck > 0)
                    }
                }
                Spacer(minLength: 0)
                Text(counts.asOf(now: entry.date))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Self.quiet)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: family == .systemSmall ? .center : .leading)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                (family == .systemSmall ? Array(all.prefix(3)) : all)
                    .map { "\($0.label) \($0.value)" }.joined(separator: ", ")
                    + ". " + counts.asOf(now: entry.date))
        } else {
            VStack(spacing: 8) {
                RobotView(look: PixelCharacterLook(robotID: "cap"), mood: .resting, cell: 2, headOnly: true)
                Text("Open Mission Control once to fill this in.")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Self.text)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func number(_ count: Count) -> some View {
        VStack(spacing: 5) {
            PixelNumber(count.value, color: count.value > 0 ? Color(rgb: count.color) : Self.quiet, cell: 4)
            Text(count.label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Self.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    private func cap(isStuck: Bool) -> some View {
        RobotView(
            look: PixelCharacterLook(robotID: "cap"),
            mood: isStuck ? .looking : .awake,
            cell: 1.7,
            headOnly: true)
            .frame(maxWidth: .infinity)
    }
}
