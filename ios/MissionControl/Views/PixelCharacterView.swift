import SwiftUI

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

/// An agent's portrait: the robot in front of a plain wall.
struct PixelCharacterView: View {
    let look: PixelCharacterLook
    var size: CGSize = CGSize(width: 78, height: 96)
    var mood: RobotMood = .awake

    var body: some View {
        let art = look.art
        let cell = min(
            size.width / CGFloat(art.body.width + 2),
            size.height / CGFloat(art.body.height + 2))
        RobotView(look: look, mood: mood, cell: cell)
            .frame(width: size.width, height: size.height)
            .background(ControlRoomColor.wall)
            .overlay {
                Rectangle().strokeBorder(ControlRoomColor.outline, lineWidth: 2)
            }
            .accessibilityHidden(true)
    }
}
