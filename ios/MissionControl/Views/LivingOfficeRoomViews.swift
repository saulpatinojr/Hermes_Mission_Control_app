import SwiftUI

/// Everything on the Office floor, from the coordinator's desk to the break
/// room. It takes plain values, so tests can draw it without a connection.
struct OfficeFloorView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let model: NativeOfficeScreenModel
    let isListMode: Bool
    let focusedOccupantID: String?
    let focusRecord: (LivingOfficeOccupant) -> NativeFocusRecord?
    let onSelect: (LivingOfficeOccupant) -> Void
    let onNeedsAttention: () -> Void
    let onSelectDocument: (HermesOutput) -> Void
    let onShowInTray: () -> Void
    /// "As of yesterday, 3:00 PM" while the board can't be reached.
    var stoppedWords: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            if let orchestrator = model.floor.orchestrator {
                desks([orchestrator])
                    .frame(maxWidth: isListMode ? .infinity : 240)
                    .frame(maxWidth: .infinity)
            }

            ForEach(model.floor.activeTeams) { area in
                VStack(alignment: .leading, spacing: 10) {
                    ControlRoomHeading(
                        title: area.team,
                        note: Self.agentCount(teamSize(area)))
                        .accessibilityHint(area.summary.statusSummary)
                    desks(area.occupants)
                }
            }

            if !model.floor.alsoHereActive.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ControlRoomHeading(
                        title: model.isDemo ? "Demo agents" : "Other agents",
                        note: Self.agentCount(model.office.alsoHere.count))
                    desks(model.floor.alsoHereActive)
                }
            }

            if !model.floor.unassignedTasks.isEmpty || !model.documentPlacement.inTray.isEmpty {
                inTray
            }

            breakRoom
        }
        // Agents move between the break room and their desks only when the
        // board says something changed.
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: model.floor)
    }

    /// The team's size as the person knows it, with the coordinator counted.
    private func teamSize(_ area: DraftingFloorTeamArea) -> Int {
        model.office.teamSummaries.first { $0.team == area.team }?.memberCount
            ?? area.summary.memberCount
    }

    static func agentCount(_ count: Int) -> String {
        count == 1 ? "1 agent" : "\(count) agents"
    }

    // MARK: Desks

    private var deskColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), alignment: .top)]
        }
        return [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .top)]
    }

    @ViewBuilder
    private func desks(_ occupants: [LivingOfficeOccupant]) -> some View {
        if isListMode {
            VStack(spacing: 0) {
                ForEach(occupants) { occupant in
                    if occupant.id != occupants.first?.id {
                        Divider().overlay(ControlRoomColor.panelLine)
                    }
                    listRow(occupant)
                }
            }
            .padding(3)
            .controlRoomPanel()
        } else {
            LazyVGrid(columns: deskColumns, alignment: .leading, spacing: 14) {
                ForEach(occupants) { occupant in
                    LivingOfficeDesk(
                        occupant: occupant,
                        reduceMotion: reduceMotion,
                        isDemo: model.isDemo,
                        isDimmed: isDimmed(occupant),
                        documentStack: model.documentPlacement.byOccupantID[occupant.id],
                        documentTitlesByOutputKey: model.documentTitlesByOutputKey,
                        frequentlyOpenedRecord: focusRecord(occupant),
                        action: { onSelect(occupant) },
                        onNeedsAttention: onNeedsAttention,
                        onSelectDocument: onSelectDocument,
                        stoppedWords: stoppedWords)
                }
            }
        }
    }

    private func isDimmed(_ occupant: LivingOfficeOccupant) -> Bool {
        focusedOccupantID != nil && focusedOccupantID != occupant.id
    }

    private func listRow(_ occupant: LivingOfficeOccupant) -> some View {
        Button {
            onSelect(occupant)
        } label: {
            HStack(spacing: 12) {
                RobotView(
                    look: occupant.card.look,
                    mood: occupant.state.robotMood,
                    cell: 2,
                    headOnly: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(occupant.displayName)
                        .font(.subheadline.bold())
                        .foregroundStyle(ControlRoomColor.ink)
                    Text(LivingOfficeCopy.roleLabel(occupant.card.sourceOrRole))
                        .font(.caption)
                        .foregroundStyle(ControlRoomColor.secondaryInk)
                    WorkTag(occupant.state.deskLabel, tone: occupant.state.tone)
                    if let task = occupant.representativeTask {
                        Text(task.title)
                            .font(.footnote)
                            .foregroundStyle(ControlRoomColor.ink)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                PanelChevron()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isDimmed(occupant) ? 0.38 : 1)
        .accessibilityLabel(occupant.accessibleDescription)
    }

    // MARK: In-tray

    private var inTray: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Work without an agent")
                .font(.headline)
                .foregroundStyle(ControlRoomColor.ink)
            if !model.floor.unassignedTasks.isEmpty {
                let count = model.floor.unassignedTasks.count
                Button(action: onShowInTray) {
                    HStack {
                        Text("\(count) \(count == 1 ? "task" : "tasks") without an agent")
                            .font(.subheadline)
                            .foregroundStyle(ControlRoomColor.ink)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        PanelChevron()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            OfficeDocumentMarkerList(
                title: "Documents with no listed agent",
                outputs: model.documentPlacement.inTray,
                remainingCount: 0,
                onSelect: onSelectDocument,
                documentTitlesByOutputKey: model.documentTitlesByOutputKey)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .controlRoomPanel()
    }

    // MARK: Break room

    private var resting: [LivingOfficeOccupant] {
        model.floor.standby + model.floor.alsoHereStandby
    }

    @ViewBuilder
    private var breakRoom: some View {
        if !resting.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ControlRoomHeading(title: "Break room", note: "\(resting.count) resting")
                if isListMode {
                    desks(resting)
                } else {
                    BreakRoomGrid(occupants: resting, isDimmed: isDimmed, onSelect: onSelect)
                }
            }
        }
    }
}

/// The agents without work, together at the coffee machine.
struct BreakRoomGrid: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let occupants: [LivingOfficeOccupant]
    let isDimmed: (LivingOfficeOccupant) -> Bool
    let onSelect: (LivingOfficeOccupant) -> Void

    private var columns: [GridItem] {
        let minimum: CGFloat = dynamicTypeSize.isAccessibilitySize ? 150 : 78
        return [GridItem(.adaptive(minimum: minimum), spacing: 6, alignment: .top)]
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
            ForEach(occupants) { occupant in
                Button {
                    onSelect(occupant)
                } label: {
                    VStack(spacing: 3) {
                        RobotView(look: occupant.card.look, mood: .resting, cell: 7.0 / 3.0)
                        Text(occupant.displayName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ControlRoomColor.ink)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(LivingOfficeCopy.roleLabel(occupant.card.sourceOrRole))
                            .font(.caption2)
                            .foregroundStyle(ControlRoomColor.secondaryInk)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(isDimmed(occupant) ? 0.38 : 1)
                .accessibilityLabel(occupant.accessibleDescription)
            }
            PixelArtView(art: RobotArtData.coffeeMachine, cell: 7.0 / 3.0)
                .padding(.top, 10)
                .frame(maxWidth: .infinity)
        }
    }
}

extension LivingOfficeOccupant {
    var displayName: String {
        card.callsign.map(NativeHumanCopy.agentDisplayName) ?? card.displayName
    }

    var accessibleDescription: String {
        let role = LivingOfficeCopy.roleLabel(card.sourceOrRole)
        let prefix = "\(displayName), \(role), \(state.accessibilityLabel)"
        guard let task = representativeTask else { return prefix }
        return "\(prefix) on \(task.title)"
    }
}

/// One agent at a desk. The front of the desk says who it is, how the work is
/// going and what the work is.
struct LivingOfficeDesk: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let occupant: LivingOfficeOccupant
    let reduceMotion: Bool
    let isDemo: Bool
    let isDimmed: Bool
    let documentStack: OfficeDocumentStack?
    let documentTitlesByOutputKey: [String: String]
    let frequentlyOpenedRecord: NativeFocusRecord?
    let action: () -> Void
    let onNeedsAttention: () -> Void
    let onSelectDocument: (HermesOutput) -> Void
    var stoppedWords: String?

    private var shouldAnimate: Bool {
        stoppedWords == nil && LivingOfficeMotionPolicy.shouldAnimate(
            state: occupant.state,
            reduceMotion: reduceMotion,
            isDemo: isDemo)
    }

    private var hasDocuments: Bool {
        guard let documentStack else { return false }
        return !documentStack.outputs.isEmpty || documentStack.remainingCount > 0
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: action) {
                VStack(spacing: 0) {
                    DeskScene(
                        look: occupant.card.look,
                        state: stoppedWords == nil ? occupant.state : .idle,
                        isMoving: shouldAnimate)
                    front
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(occupant.accessibleDescription)
            .accessibilityAction(named: Text("Show tasks that need attention")) {
                onNeedsAttention()
            }

            if hasDocuments, let documentStack {
                OfficeDocumentMarkerList(
                    title: "Documents",
                    outputs: documentStack.outputs,
                    remainingCount: documentStack.remainingCount,
                    onSelect: onSelectDocument,
                    documentTitlesByOutputKey: documentTitlesByOutputKey)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            // The front of the desk starts just under the desktop.
            ControlRoomColor.panel
                .overlay(ControlRoomColor.accent.opacity(
                    NativeDeskWear.tintOpacity(focusCount: frequentlyOpenedRecord?.count ?? 0)))
                .overlay {
                    Rectangle().strokeBorder(ControlRoomColor.outline, lineWidth: 3)
                }
                .padding(.top, DeskScene.height - 3)
        }
        .opacity(isDimmed ? 0.38 : stoppedWords == nil ? 1 : 0.7)
    }

    private var front: some View {
        VStack(alignment: .leading, spacing: 3) {
            nameAndRole
            WorkTag(occupant.state.deskLabel, tone: occupant.state.tone)
            Text(occupant.representativeTask?.title ?? "No task is assigned.")
                .font(.footnote.weight(.medium))
                .foregroundStyle(ControlRoomColor.ink)
                .nativeReservedLineLimit(2, dynamicTypeSize: dynamicTypeSize)
                .padding(.top, 2)
            if let stoppedWords {
                Text(stoppedWords)
                    .font(.caption)
                    .foregroundStyle(ControlRoomColor.secondaryInk)
            } else if let task = occupant.representativeTask {
                Text("Created \(HumanTimeFormatter.label(task.createdAt))")
                    .font(.caption)
                    .foregroundStyle(ControlRoomColor.secondaryInk)
            }
            if occupant.counts.activeCount > 1 {
                Text(occupant.counts.nonzeroSummary)
                    .font(.caption)
                    .foregroundStyle(ControlRoomColor.secondaryInk)
            }
            if let record = frequentlyOpenedRecord {
                let unit = record.count == 1 ? "time" : "times"
                Text("Focused \(record.count) \(unit), last \(HumanTimeFormatter.label(record.lastFocusedAt))")
                    .font(.caption)
                    .foregroundStyle(ControlRoomColor.secondaryInk)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 12)
        .padding(.top, 7)
        .padding(.bottom, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var nameAndRole: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(occupant.displayName)
                .font(.callout.bold())
                .foregroundStyle(ControlRoomColor.ink)
            Text(LivingOfficeCopy.roleLabel(occupant.card.sourceOrRole))
                .font(.caption)
                .foregroundStyle(ControlRoomColor.secondaryInk)
        }
        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
        .minimumScaleFactor(0.8)
    }
}

/// The robot behind its desk, with its monitor and the thing it works with.
struct DeskScene: View {
    @Environment(\.colorScheme) private var colorScheme
    let look: PixelCharacterLook
    let state: LivingOfficeState
    let isMoving: Bool
    @State private var isRaised = false
    /// A small jump when the work changes, never without a change.
    @State private var hop: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let cell: CGFloat = 3
    private static let rows = 36
    private static let desktop = 30
    /// From the robot's left edge, tool included, to the end of the desk.
    private static let robotColumns = 37
    static let height = CGFloat(rows) * cell

    var body: some View {
        ZStack {
            Canvas { context, size in
                drawBehind(in: context, columns: columns(size))
            }
            Canvas { context, size in
                context.draw(
                    look.art,
                    mood: state.robotMood,
                    at: point(columns(size) - Self.robotColumns, Self.desktop - 21),
                    cell: Self.cell)
            }
            .offset(y: isRaised ? -2 : 0)
            .offset(y: hop)
            Canvas { context, size in
                drawInFront(in: context, columns: columns(size), width: size.width)
            }
        }
        .frame(height: Self.height)
        .clipped()
        .accessibilityHidden(true)
        .onAppear { isRaised = isMoving }
        .onChange(of: isMoving) { _, moving in isRaised = moving }
        .animation(
            isMoving ? .easeInOut(duration: 1.35).repeatForever(autoreverses: true) : nil,
            value: isRaised)
        .onChange(of: state) { _, _ in
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                hop = -8
            } completion: {
                withAnimation(.easeIn(duration: 0.16)) { hop = 0 }
            }
        }
    }

    private func columns(_ size: CGSize) -> Int {
        Int((size.width / Self.cell).rounded(.down))
    }

    private func point(_ x: Int, _ y: Int) -> CGPoint {
        CGPoint(x: CGFloat(x) * Self.cell, y: CGFloat(y) * Self.cell)
    }

    private var monitor: PixelArt {
        let night = colorScheme == .dark
        switch state {
        case .running:
            return night ? RobotArtData.monitorWorkingNight : RobotArtData.monitorWorkingDay
        case .blocked:
            return night ? RobotArtData.monitorStuckNight : RobotArtData.monitorStuckDay
        case .review:
            return night ? RobotArtData.monitorReviewNight : RobotArtData.monitorReviewDay
        case .queued:
            return night ? RobotArtData.monitorReadyNight : RobotArtData.monitorReadyDay
        case .doneForNow, .idle:
            return night ? RobotArtData.monitorAsleepNight : RobotArtData.monitorAsleepDay
        }
    }

    private func drawBehind(in context: GraphicsContext, columns: Int) {
        let night = colorScheme == .dark
        if night, state.tone != .quiet {
            // At night a lit monitor glows.
            let center = point(13, 22)
            let radius = 15 * Self.cell
            context.fill(
                Path(ellipseIn: CGRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2,
                    height: radius * 2)),
                with: .radialGradient(
                    Gradient(colors: [
                        state.tone.screenColor.opacity(0.45),
                        state.tone.screenColor.opacity(0),
                    ]),
                    center: center,
                    startRadius: 0,
                    endRadius: radius))
        }
        context.draw(
            night ? RobotArtData.chairNight : RobotArtData.chairDay,
            at: point(columns - 29, Self.desktop - 15),
            cell: Self.cell)
    }

    private func drawInFront(in context: GraphicsContext, columns: Int, width: CGFloat) {
        let cell = Self.cell
        context.draw(monitor, at: point(3, Self.desktop - 16), cell: cell)
        let thing = look.art.deskItem
        context.draw(
            thing,
            at: point(columns - 11, Self.desktop - Self.usedRows(of: thing)),
            cell: cell)

        func board(_ row: Int, _ rows: Int, _ color: Color) {
            context.fillCells(
                CGRect(
                    x: 0,
                    y: CGFloat(Self.desktop + row) * cell,
                    width: width,
                    height: CGFloat(rows) * cell),
                color)
        }
        board(0, 6, ControlRoomColor.outline)
        let inside = CGRect(
            x: cell,
            y: CGFloat(Self.desktop + 1) * cell,
            width: max(0, width - 2 * cell),
            height: 4 * cell)
        context.fillCells(inside, ControlRoomColor.deskTop)
        context.fillCells(
            CGRect(x: inside.minX, y: inside.minY, width: inside.width, height: cell),
            ControlRoomColor.deskLight)
        context.fillCells(
            CGRect(x: inside.minX, y: inside.maxY - cell, width: inside.width, height: cell),
            ControlRoomColor.deskShade)
    }

    /// Items differ in height; each one stands on the desk.
    private static func usedRows(of art: PixelArt) -> Int {
        (art.runs.map(\.y).max() ?? 0) + 1
    }
}
