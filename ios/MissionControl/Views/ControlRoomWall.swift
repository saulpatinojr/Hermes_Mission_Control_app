import SwiftUI

/// The far wall of the Office: windows, lamps and the big screen with the
/// four counts that matter most. Each count opens its list of tasks.
struct ControlRoomWall: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let note: String?
    let workload: NativeWorkloadSnapshot
    let onSelect: (WorkloadCounter) -> Void
    /// Shown in place of the four counts.
    var message: Message?

    struct Message: Equatable {
        var title: String
        var words: String
        /// The room is dim while the board can't be reached.
        var isStopped = false
    }

    static let counters: [WorkloadCounter] = [.workingNow, .stuck, .waitingForReview, .linedUp]

    private static let cell: CGFloat = 3
    private static let rows = 62
    private static let screenTop = 11
    private static let screenRows = 38

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            largeTextScreen
        } else {
            GeometryReader { proxy in
                let screen = Self.screenColumns(width: proxy.size.width)
                ZStack(alignment: .top) {
                    Canvas { context, size in
                        drawWall(in: context, width: size.width)
                    }
                    .accessibilityHidden(true)
                    if message?.isStopped == true {
                        Color.black.opacity(0.45)
                            .accessibilityHidden(true)
                    }
                    screenContent
                        .padding(.horizontal, 6)
                        .padding(.vertical, 9)
                        .frame(
                            width: CGFloat(screen.count - 4) * Self.cell,
                            height: CGFloat(Self.screenRows) * Self.cell)
                        .padding(.top, CGFloat(Self.screenTop) * Self.cell)
                }
            }
            .frame(height: CGFloat(Self.rows) * Self.cell)
        }
    }

    @ViewBuilder
    private var screenContent: some View {
        if let message {
            VStack(spacing: 5) {
                Text(message.title)
                    .font(message.isStopped ? .largeTitle.weight(.heavy) : .title3.bold())
                    .foregroundStyle(message.isStopped ? ControlRoomColor.screenQuiet : .white)
                Text(message.words)
                    .font(.footnote)
                    .foregroundStyle(ControlRoomColor.screenText)
                    .multilineTextAlignment(.center)
            }
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        } else {
            counts
        }
    }

    private var counts: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                Spacer(minLength: 4)
                if let note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(ControlRoomColor.screenText)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 6)
            Spacer(minLength: 4)
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(Self.counters) { counter in
                    let count = workload.counter(counter)?.count ?? 0
                    Button {
                        onSelect(counter)
                    } label: {
                        VStack(spacing: 7) {
                            PixelNumber(count, color: Self.color(for: counter, count: count), cell: 5)
                            Text(Self.shortLabel(counter))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ControlRoomColor.screenText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(counter.label), \(count)")
                    .accessibilityHint("Opens the matching task list.")
                }
            }
        }
    }

    /// With very large text the scene makes room for the words.
    private var largeTextScreen: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(message?.title ?? title)
                .font(.headline)
                .foregroundStyle(.white)
            if let words = message?.words ?? note {
                Text(words)
                    .font(.caption)
                    .foregroundStyle(ControlRoomColor.screenText)
            }
            ForEach(message == nil ? Self.counters : []) { counter in
                let count = workload.counter(counter)?.count ?? 0
                Button {
                    onSelect(counter)
                } label: {
                    HStack {
                        Text(counter.label)
                            .foregroundStyle(ControlRoomColor.screenText)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Text("\(count)")
                            .bold()
                            .foregroundStyle(Self.color(for: counter, count: count))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(counter.label), \(count)")
                .accessibilityHint("Opens the matching task list.")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .controlRoomScreen()
    }

    private static func shortLabel(_ counter: WorkloadCounter) -> String {
        switch counter {
        case .workingNow: "Working"
        case .stuck: "Stuck"
        case .waitingForReview: "To review"
        case .linedUp: "Ready"
        case .unassigned: "Unassigned"
        case .stoppedUnexpectedly: "Stopped"
        }
    }

    private static func color(for counter: WorkloadCounter, count: Int) -> Color {
        guard count > 0 else { return ControlRoomColor.screenQuiet }
        switch counter {
        case .workingNow: return WorkTone.working.screenColor
        case .stuck, .stoppedUnexpectedly: return WorkTone.stuck.screenColor
        case .waitingForReview: return WorkTone.review.screenColor
        case .linedUp, .unassigned: return WorkTone.ready.screenColor
        }
    }

    /// Where the screen hangs, in cells: centered, with room for a window on
    /// each side.
    static func screenColumns(width: CGFloat) -> Range<Int> {
        let columns = Int((width / cell).rounded(.down))
        let length = min(max(columns - 38, 60), 121)
        let start = max(0, (columns - length) / 2)
        return start..<(start + length)
    }

    private func drawWall(in context: GraphicsContext, width: CGFloat) {
        let cell = Self.cell
        let columns = Int((width / cell).rounded(.up))
        let night = colorScheme == .dark

        func box(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ color: Color) {
            context.fillCells(
                CGRect(
                    x: CGFloat(x) * cell,
                    y: CGFloat(y) * cell,
                    width: CGFloat(width) * cell,
                    height: CGFloat(height) * cell),
                color)
        }

        box(0, 0, columns, Self.rows, ControlRoomColor.wall)
        for x in stride(from: 0, to: columns, by: 22) {
            box(x, 0, 1, Self.rows, ControlRoomColor.wallLine)
        }
        box(0, Self.rows - 5, columns, 1, ControlRoomColor.outline)
        box(0, Self.rows - 4, columns, 4, ControlRoomColor.skirting)
        box(0, Self.rows - 1, columns, 1, ControlRoomColor.skirtingShade)

        let screen = Self.screenColumns(width: width)
        let middle = (screen.lowerBound + screen.upperBound) / 2
        let lamps = [middle - screen.count * 2 / 5, middle, middle + screen.count * 2 / 5]
        if night {
            for lamp in lamps {
                drawGlow(
                    in: context,
                    center: CGPoint(x: CGFloat(lamp) * cell, y: 5 * cell),
                    radius: 20 * cell)
            }
        }
        for lamp in lamps {
            box(lamp, 0, 1, 3, ControlRoomColor.outline)
            box(lamp - 6, 3, 13, 2, ControlRoomColor.lamp)
            box(lamp - 6, 5, 13, 1, ControlRoomColor.outline)
        }

        // One window on each side of the screen, more on a wide display.
        var left = screen.lowerBound - 17
        while left >= 0 {
            drawWindow(at: left, night: night, isLast: false, box: box)
            left -= 28
        }
        var right = screen.upperBound + 4
        var isFirst = true
        while right + 13 <= columns {
            drawWindow(at: right, night: night, isLast: isFirst, box: box)
            isFirst = false
            right += 28
        }

        let start = screen.lowerBound
        let length = screen.count
        box(start, 9, length, 43, ControlRoomColor.screenFrame)
        box(start + 2, Self.screenTop, length - 4, Self.screenRows, ControlRoomColor.screen)
        box(start + 12, 52, 2, 5, ControlRoomColor.screenFrame)
        box(start + length - 14, 52, 2, 5, ControlRoomColor.screenFrame)
        drawOrbit(in: context, center: CGPoint(x: CGFloat(middle) * cell, y: 30 * cell))
    }

    private func drawWindow(
        at x: Int,
        night: Bool,
        isLast: Bool,
        box: (Int, Int, Int, Int, Color) -> Void
    ) {
        box(x, 10, 13, 34, ControlRoomColor.outline)
        box(x + 1, 11, 11, 32, ControlRoomColor.sky)
        if night {
            let star = Color(rgb: 0xE8F0FF)
            for (dx, dy) in [(3, 4), (8, 2), (6, 9), (2, 14), (9, 17), (4, 22), (7, 26), (2, 28)] {
                box(x + 1 + dx, 11 + dy, 1, 1, star)
            }
            if isLast {
                box(x + 5, 15, 3, 5, Color(rgb: 0xF6EFD2))
                box(x + 4, 16, 5, 3, Color(rgb: 0xF6EFD2))
                box(x + 6, 16, 1, 1, Color(rgb: 0xD8CFA8))
            }
        } else {
            if isLast {
                box(x + 7, 12, 3, 5, Color(rgb: 0xFFE07A))
                box(x + 6, 13, 5, 3, Color(rgb: 0xFFE07A))
            }
            box(x + 2, 19, 7, 2, .white)
            box(x + 4, 17, 4, 2, .white)
            box(x + 5, 33, 6, 2, .white)
            box(x + 6, 32, 3, 1, .white)
        }
        box(x + 1, 26, 11, 1, ControlRoomColor.outline)
        box(x - 1, 44, 15, 2, ControlRoomColor.skirting)
        box(x - 1, 46, 15, 1, ControlRoomColor.outline)
    }

    private func drawGlow(in context: GraphicsContext, center: CGPoint, radius: CGFloat) {
        let glow = Color(rgb: 0xFFE3A1)
        let rect = CGRect(
            x: center.x - radius,
            y: center.y - radius * 0.6,
            width: radius * 2,
            height: radius * 1.2)
        context.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(
                Gradient(colors: [glow.opacity(0.32), glow.opacity(0)]),
                center: center,
                startRadius: 0,
                endRadius: radius))
    }

    /// The orbit from the app's icon, faint behind the numbers.
    private func drawOrbit(in context: GraphicsContext, center: CGPoint) {
        var tilted = context
        tilted.translateBy(x: center.x, y: center.y)
        tilted.rotate(by: .degrees(-24))
        tilted.stroke(
            Path(ellipseIn: CGRect(x: -106, y: -38, width: 212, height: 76)),
            with: .color(Color(rgb: 0xCFE3FA).opacity(0.18)),
            lineWidth: 2)
    }
}

extension View {
    /// The dark display with its frame, as on the Office wall.
    func controlRoomScreen() -> some View {
        background(ControlRoomColor.screen)
            .overlay {
                Rectangle().strokeBorder(ControlRoomColor.screenFrame, lineWidth: 6)
            }
    }
}

/// The strip above the room that says what waits on the person.
struct OfficeNeedsYouStrip: View {
    let title: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                ControlRoomGlyphView(glyph: .flag, color: ControlRoomColor.stuck)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(ControlRoomColor.ink)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(ControlRoomColor.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                PanelChevron()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(ControlRoomColor.noticeFill, in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(ControlRoomColor.noticeLine, lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the list of tasks waiting on you.")
    }
}
