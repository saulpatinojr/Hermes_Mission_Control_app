import SwiftUI
import UIKit

/// The colors of the Office and the Overview: a sunny room by day and the
/// same room at night. They follow the light or dark setting.
enum ControlRoomColor {
    static let page = dynamic(day: 0xFFFFFF, night: 0x0B1528)
    static let floor = dynamic(day: 0xEEDFC6, night: 0x14213D)
    static let floorShade = dynamic(day: 0xEAD9BD, night: 0x172544)
    static let floorLine = dynamic(day: 0xE2CFAE, night: 0x101B33)
    static let wall = dynamic(day: 0xBFD8F6, night: 0x1B2D52)
    static let wallLine = dynamic(day: 0xB1CDEF, night: 0x213763)
    static let skirting = dynamic(day: 0xF3F7FC, night: 0x2C4573)
    static let skirtingShade = dynamic(day: 0xC8D3E3, night: 0x1A2A4B)
    static let lamp = dynamic(day: 0xFFFFFF, night: 0xFFE3A1)
    static let sky = dynamic(day: 0x7FC4F7, night: 0x0A1530)
    static let panel = dynamic(day: 0xFFFFFF, night: 0x1B2C4F)
    static let panelLine = dynamic(day: 0xD9DFE9, night: 0x34486F)
    static let tile = dynamic(day: 0xE3EDFB, night: 0x0E1A31)
    static let ink = dynamic(day: 0x0B1A30, night: 0xF1F5FC)
    static let secondaryInk = dynamic(day: 0x51607A, night: 0xA7B5CE)
    static let accent = dynamic(day: 0x1D62C9, night: 0x86BDFF)
    static let onAccent = dynamic(day: 0xFFFFFF, night: 0x0B1A30)
    /// The page a document is read on.
    static let paper = dynamic(day: 0xFFFDF8, night: 0x101C35)
    static let deskTop = dynamic(day: 0xC9935C, night: 0x8A6A4C)
    static let deskLight = dynamic(day: 0xD9B38D, night: 0xAD9782)
    static let deskShade = dynamic(day: 0x86694D, night: 0x5E4E42)
    static let screenFrame = dynamic(day: 0x53637F, night: 0x33476B)
    static let noticeFill = dynamic(day: 0xFFF0DC, night: 0x3A2812)
    static let noticeLine = dynamic(day: 0xF0BE82, night: 0x7A5120)

    /// The outline around every object, the same by day and by night.
    static let outline = Color(rgb: 0x0B1A30)
    static let screen = Color(rgb: 0x0A1730)
    static let screenText = Color(rgb: 0xDCE7F8)
    static let screenQuiet = Color(rgb: 0x8FA3C4)

    static let working = dynamic(day: 0x157A4A, night: 0x5BE39A)
    static let stuck = dynamic(day: 0xB4500A, night: 0xFFB057)
    static let review = dynamic(day: 0x6A3FC4, night: 0xC2A6FF)
    static let ready = dynamic(day: 0x1D62C9, night: 0x86BDFF)
    static let failed = dynamic(day: 0xB3261E, night: 0xFF9B92)

    private static func dynamic(day: UInt32, night: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            UIColor(rgb: traits.userInterfaceStyle == .dark ? night : day)
        })
    }
}

extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xff) / 255,
            green: CGFloat((rgb >> 8) & 0xff) / 255,
            blue: CGFloat(rgb & 0xff) / 255,
            alpha: 1)
    }
}

/// The color of a piece of work, on a panel and on the dark wall screen.
enum WorkTone: Equatable {
    case working
    case stuck
    case review
    case ready
    case quiet

    var color: Color {
        switch self {
        case .working: ControlRoomColor.working
        case .stuck: ControlRoomColor.stuck
        case .review: ControlRoomColor.review
        case .ready: ControlRoomColor.ready
        case .quiet: ControlRoomColor.secondaryInk
        }
    }

    /// The wall screen is dark in both settings, so its colors never change.
    var screenColor: Color {
        switch self {
        case .working: Color(rgb: 0x5BE39A)
        case .stuck: Color(rgb: 0xFFB057)
        case .review: Color(rgb: 0xC2A6FF)
        case .ready: Color(rgb: 0x86BDFF)
        case .quiet: ControlRoomColor.screenQuiet
        }
    }
}

extension NativeStatusTone {
    /// The same meaning as `color`, dark enough to read as small text.
    var controlRoomColor: Color {
        switch self {
        case .live: ControlRoomColor.working
        case .cached: ControlRoomColor.stuck
        case .offline: ControlRoomColor.failed
        case .neutral: ControlRoomColor.secondaryInk
        }
    }
}

extension NativeFeedStatus {
    var controlRoomColor: Color {
        switch self {
        case .live: NativeStatusTone.live.controlRoomColor
        case .cached: NativeStatusTone.cached.controlRoomColor
        case .offline: NativeStatusTone.offline.controlRoomColor
        case .demo, .capabilityOff: NativeStatusTone.neutral.controlRoomColor
        }
    }
}

extension LivingOfficeState {
    var tone: WorkTone {
        switch self {
        case .running: .working
        case .blocked: .stuck
        case .review: .review
        case .queued: .ready
        case .doneForNow, .idle: .quiet
        }
    }
}

extension HermesRequestStatus {
    var tone: WorkTone {
        switch self {
        case .running: .working
        case .blocked: .stuck
        case .review: .review
        case .triage, .todo, .ready: .ready
        case .done, .archived: .quiet
        }
    }

    var robotMood: RobotMood {
        switch self {
        case .running: .awake
        case .blocked: .stuck
        case .triage, .todo, .ready, .review: .looking
        case .done, .archived: .resting
        }
    }
}

extension InsightWorkGroup {
    var tone: WorkTone {
        switch self {
        case .running: .working
        case .blocked: .stuck
        case .review: .review
        case .queued: .ready
        }
    }

    var robotMood: RobotMood {
        switch self {
        case .running: .awake
        case .blocked: .stuck
        case .review, .queued: .looking
        }
    }
}

extension InsightActivityKind {
    var tone: WorkTone {
        switch self {
        case .completed: .working
        case .blocked, .failed: .stuck
        case .approvalRequired: .review
        }
    }
}

extension View {
    /// A white (at night, navy) board with the same thick outline as the
    /// furniture.
    func controlRoomPanel() -> some View {
        background(ControlRoomColor.panel)
            .overlay {
                Rectangle().strokeBorder(ControlRoomColor.outline, lineWidth: 3)
            }
    }
}

/// A colored square and its words. The words carry the meaning; the color
/// only repeats it.
struct WorkTag: View {
    let text: String
    let color: Color

    init(_ text: String, tone: WorkTone) {
        self.text = text
        color = tone.color
    }

    init(_ text: String, color: Color) {
        self.text = text
        self.color = color
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Rectangle()
                .fill(color)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(text)
                .font(.caption.bold())
                .foregroundStyle(color)
        }
    }
}

/// The arrow at the end of a row that opens something.
struct PanelChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.caption.bold())
            .foregroundStyle(ControlRoomColor.secondaryInk)
            .accessibilityHidden(true)
    }
}

/// A heading on the floor, with a short note at the far end.
struct ControlRoomHeading: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    var note: String?

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        layout {
            Text(title)
                .font(.title2.weight(.heavy))
                .foregroundStyle(ControlRoomColor.ink)
                .accessibilityAddTraits(.isHeader)
            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 0)
            }
            if let note {
                Text(note)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(ControlRoomColor.secondaryInk)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A number in the wall screen's own digits. It grows with the text size.
struct PixelNumber: View {
    let value: Int
    let color: Color
    @ScaledMetric private var cell: CGFloat

    init(_ value: Int, color: Color, cell: CGFloat) {
        self.value = value
        self.color = color
        _cell = ScaledMetric(wrappedValue: cell, relativeTo: .body)
    }

    private static let digits: [Character: [String]] = [
        "0": [".##.", "#..#", "#..#", "#..#", "#..#", "#..#", ".##."],
        "1": ["..#.", ".##.", "..#.", "..#.", "..#.", "..#.", ".###"],
        "2": [".##.", "#..#", "...#", "..#.", ".#..", "#...", "####"],
        "3": ["###.", "...#", "...#", ".##.", "...#", "...#", "###."],
        "4": ["#..#", "#..#", "#..#", "####", "...#", "...#", "...#"],
        "5": ["####", "#...", "###.", "...#", "...#", "#..#", ".##."],
        "6": [".##.", "#...", "#...", "###.", "#..#", "#..#", ".##."],
        "7": ["####", "...#", "...#", "..#.", "..#.", ".#..", ".#.."],
        "8": [".##.", "#..#", "#..#", ".##.", "#..#", "#..#", ".##."],
        "9": [".##.", "#..#", "#..#", ".###", "...#", "...#", ".##."],
    ]

    var body: some View {
        let characters = Array(String(max(0, value)))
        Canvas { context, _ in
            for (index, character) in characters.enumerated() {
                let rows = Self.digits[character] ?? []
                for (y, row) in rows.enumerated() {
                    for (x, mark) in row.enumerated() where mark == "#" {
                        context.fillCells(
                            CGRect(
                                x: CGFloat(index * 5 + x) * cell,
                                y: CGFloat(y) * cell,
                                width: cell,
                                height: cell),
                            color)
                    }
                }
            }
        }
        .frame(width: CGFloat(characters.count * 5 - 1) * cell, height: 7 * cell)
        .accessibilityLabel("\(value)")
    }
}

/// Small two-color marks for the rows of the Overview.
enum ControlRoomGlyph {
    case board
    case agent
    case activity
    case flag
    case document

    fileprivate var rows: [String] {
        switch self {
        case .board:
            ["............", ".##########.", ".#..#..#..#.", ".#oo#oo#..#.",
             ".#oo#..#oo#.", ".#..#..#oo#.", ".#oo#..#..#.", ".#oo#..#..#.",
             ".#..#..#..#.", ".##########.", "............", "............"]
        case .agent:
            [".....##.....", ".....##.....", "..########..", "..#......#..",
             "..#.o..o.#..", "..#.o..o.#..", "..#......#..", "..########..",
             "....####....", ".##########.", ".#.oooooo.#.", ".#.oooooo.#."]
        case .activity:
            ["............", ".....#......", ".....#......", "....###.....",
             "....#.#.....", "####..#..###", "......#.o#..", "......#.#...",
             ".......##...", ".......#....", "............", "............"]
        case .flag:
            ["..##........", "..######....", "..########..", "..########..",
             "..########..", "..######....", "..##........", "..##........",
             "..##........", "..##........", "..##........", "..##........"]
        case .document:
            ["..######....", "..#....##...", "..#....###..", "..#......#..",
             "..#.oooo.#..", "..#......#..", "..#.oooo.#..", "..#......#..",
             "..#.ooo..#..", "..#......#..", "..########..", "............"]
        }
    }
}

struct ControlRoomGlyphView: View {
    let glyph: ControlRoomGlyph
    var color: Color = ControlRoomColor.ink
    var cell: CGFloat = 2

    var body: some View {
        Canvas { context, _ in
            for (y, row) in glyph.rows.enumerated() {
                for (x, mark) in row.enumerated() where mark != "." {
                    context.fillCells(
                        CGRect(
                            x: CGFloat(x) * cell,
                            y: CGFloat(y) * cell,
                            width: cell,
                            height: cell),
                        mark == "o" ? ControlRoomColor.accent : color)
                }
            }
        }
        .frame(width: 12 * cell, height: 12 * cell)
        .accessibilityHidden(true)
    }
}

/// The wooden floor under the desks: one small tile of planks, repeated.
struct ControlRoomFloor: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image(uiImage: colorScheme == .dark ? Self.night : Self.day)
            .resizable(resizingMode: .tile)
            .accessibilityHidden(true)
    }

    private static let day = planks(plank: 0xEEDFC6, shade: 0xEAD9BD, line: 0xE2CFAE)
    private static let night = planks(plank: 0x14213D, shade: 0x172544, line: 0x101B33)

    private static func planks(plank: UInt32, shade: UInt32, line: UInt32) -> UIImage {
        let cell: CGFloat = 3
        let columns: CGFloat = 160
        let joints: [CGFloat] = [23, 94, 140, 57, 8, 116]
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        let size = CGSize(width: columns * cell, height: CGFloat(joints.count) * 9 * cell)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            for (row, joint) in joints.enumerated() {
                let top = CGFloat(row) * 9 * cell
                UIColor(rgb: row.isMultiple(of: 2) ? plank : shade).setFill()
                context.fill(CGRect(x: 0, y: top, width: size.width, height: 9 * cell))
                UIColor(rgb: line).setFill()
                context.fill(CGRect(x: 0, y: top + 8 * cell, width: size.width, height: cell))
                context.fill(CGRect(x: joint * cell, y: top, width: cell, height: 8 * cell))
            }
        }
    }
}
