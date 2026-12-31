import SwiftUI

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
