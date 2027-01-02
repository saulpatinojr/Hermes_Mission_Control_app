import SwiftUI

// Shared with the home screen widget, so nothing here may use the app's own
// state or lists.

extension Color {
    init(rgb: UInt32) {
        self.init(
            red: Double((rgb >> 16) & 0xff) / 255,
            green: Double((rgb >> 8) & 0xff) / 255,
            blue: Double(rgb & 0xff) / 255)
    }
}

extension GraphicsContext {
    /// Draws the art with its top left cell at `origin`, in cells of `cell`
    /// points. Edges stay sharp: no smoothing between cells.
    func draw(_ art: PixelArt, at origin: CGPoint, cell: CGFloat) {
        for run in art.runs {
            let rect = CGRect(
                x: origin.x + CGFloat(run.x) * cell,
                y: origin.y + CGFloat(run.y) * cell,
                width: CGFloat(run.length) * cell,
                height: cell)
            fillCells(rect, Color(rgb: run.color))
        }
    }

    func draw(_ robot: RobotArt, mood: RobotMood, at origin: CGPoint, cell: CGFloat) {
        draw(robot.body, at: origin, cell: cell)
        for eye in robot.eyes(for: mood) where eye.count == 2 {
            fillCells(
                CGRect(
                    x: origin.x + CGFloat(eye[0]) * cell,
                    y: origin.y + CGFloat(eye[1]) * cell,
                    width: cell,
                    height: cell),
                Color(rgb: robot.eyeColor))
        }
    }

    func fillCells(_ rect: CGRect, _ color: Color) {
        fill(Path(rect), with: .color(color), style: FillStyle(eoFill: false, antialiased: false))
    }
}

/// One drawing at a fixed cell size.
struct PixelArtView: View {
    let art: PixelArt
    let cell: CGFloat

    var body: some View {
        Canvas { context, _ in
            context.draw(art, at: .zero, cell: cell)
        }
        .frame(width: CGFloat(art.width) * cell, height: CGFloat(art.height) * cell)
        .accessibilityHidden(true)
    }
}

/// An agent's robot, whole or just its head.
struct RobotView: View {
    let look: PixelCharacterLook
    var mood: RobotMood = .awake
    var cell: CGFloat = 3
    var headOnly = false

    /// The head ends at the neck, 14 cells down on every robot.
    static let headRows = 14

    var body: some View {
        let art = look.art
        Canvas { context, _ in
            context.draw(art, mood: mood, at: .zero, cell: cell)
        }
        .frame(
            width: CGFloat(art.body.width) * cell,
            height: CGFloat(headOnly ? Self.headRows : art.body.height) * cell)
        .clipped()
        .accessibilityHidden(true)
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
