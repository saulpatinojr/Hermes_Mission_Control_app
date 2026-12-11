import SwiftUI

struct LivingOfficeTeamArea: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let summary: LivingOfficeTeamSummary
    let occupants: [LivingOfficeOccupant]
    let reducedMotion: Bool
    let isDemo: Bool
    let isListMode: Bool
    let focusedOccupantID: String?
    let documentStacks: [String: OfficeDocumentStack]
    let focusRecordForDesk: (LivingOfficeOccupant) -> NativeFocusRecord?
    let onSelect: (LivingOfficeOccupant) -> Void
    let onNeedsAttention: () -> Void
    let onSelectDocument: (HermesOutput) -> Void

    private var deskColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), alignment: .top)]
        }
        return [GridItem(.adaptive(minimum: 140), spacing: 12, alignment: .top)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(summary.team)
                    .font(.title3.bold())
                Text("\(summary.memberCount) roster members")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(summary.statusSummary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if isListMode {
                LazyVStack(spacing: 10) {
                    ForEach(occupants) { occupant in
                        desk(occupant)
                    }
                }
            } else {
                LazyVGrid(columns: deskColumns, alignment: .leading, spacing: 12) {
                    ForEach(occupants) { occupant in
                        desk(occupant)
                    }
                }
            }
        }
        .padding(14)
        .background(
            LinearGradient(
                colors: [
                    Color.accentColor.opacity(0.10),
                    Color.accentColor.opacity(0.035),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }

    private func desk(_ occupant: LivingOfficeOccupant) -> some View {
        LivingOfficeDesk(
            occupant: occupant,
            reduceMotion: reducedMotion,
            isDemo: isDemo,
            isDimmed: focusedOccupantID != nil && focusedOccupantID != occupant.id,
            documentStack: documentStacks[occupant.id],
            frequentlyOpenedRecord: focusRecordForDesk(occupant),
            action: { onSelect(occupant) },
            onNeedsAttention: onNeedsAttention,
            onSelectDocument: onSelectDocument)
    }
}

struct LivingOfficeDesk: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let occupant: LivingOfficeOccupant
    let reduceMotion: Bool
    let isDemo: Bool
    let isDimmed: Bool
    let documentStack: OfficeDocumentStack?
    let frequentlyOpenedRecord: NativeFocusRecord?
    let action: () -> Void
    let onNeedsAttention: () -> Void
    let onSelectDocument: (HermesOutput) -> Void
    @State private var bobbing = false

    private var shouldAnimate: Bool {
        LivingOfficeMotionPolicy.shouldAnimate(
            state: occupant.state,
            reduceMotion: reduceMotion,
            isDemo: isDemo)
    }

    private var displayName: String {
        occupant.card.callsign.map(NativeHumanCopy.agentDisplayName) ?? occupant.card.displayName
    }

    private var role: String {
        LivingOfficeCopy.roleLabel(occupant.card.sourceOrRole)
    }

    private var accessibleDescription: String {
        let prefix = "\(displayName), \(role), \(occupant.state.accessibilityLabel)"
        guard let task = occupant.representativeTask else { return prefix }
        return "\(prefix) on \(task.title)"
    }

    var body: some View {
        VStack(spacing: 8) {
            Button(action: action) {
                deskContent
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibleDescription)
            .accessibilityAction(named: Text("Show tasks waiting on you")) {
                onNeedsAttention()
            }

            if occupant.state == .blocked {
                Button(action: onNeedsAttention) {
                    Label("Stuck — needs a look", systemImage: "flag.fill")
                        .font(.caption.bold())
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1, reservesSpace: !dynamicTypeSize.isAccessibilitySize)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
                .padding(.horizontal, 10)
            } else {
                Text("Stuck — needs a look")
                    .font(.caption.bold())
                    .lineLimit(1, reservesSpace: true)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 10)
                    .background(Color.clear, in: Capsule())
                    .hidden()
                    .accessibilityHidden(true)
            }

            OfficeDocumentMarkerList(
                title: "Documents",
                outputs: documentStack?.outputs ?? [],
                remainingCount: documentStack?.remainingCount ?? 0,
                onSelect: onSelectDocument,
                reserveDeskSlots: true)
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.primary.opacity(0.035))
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.accentColor.opacity(
                        NativeDeskWear.tintOpacity(
                            focusCount: frequentlyOpenedRecord?.count ?? 0)))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .opacity(isDimmed ? 0.38 : 1)
        .onAppear { bobbing = shouldAnimate }
        .onChange(of: shouldAnimate) { _, allowed in bobbing = allowed }
        .animation(
            shouldAnimate
                ? .easeInOut(duration: 1.35).repeatForever(autoreverses: true)
                : nil,
            value: bobbing)
    }

    private var deskContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            deskScene
                .frame(height: 126)

            Text(displayName)
                .font(.headline)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1, reservesSpace: !dynamicTypeSize.isAccessibilitySize)
                .truncationMode(.tail)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .center)

            Text(role)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2, reservesSpace: !dynamicTypeSize.isAccessibilitySize)
                .truncationMode(.tail)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .top)

            if occupant.state != .blocked {
                HStack(spacing: 4) {
                    Image(systemName: stateSymbol)
                        .foregroundStyle(stateTint)
                    Text(occupant.state.label)
                        .foregroundStyle(.primary)
                }
                .font(.caption2.bold())
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1, reservesSpace: !dynamicTypeSize.isAccessibilitySize)
                .truncationMode(.tail)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            } else {
                Text("Working")
                    .font(.caption2.bold())
                    .lineLimit(1, reservesSpace: true)
                    .hidden()
                    .accessibilityHidden(true)
            }

            if let task = occupant.representativeTask {
                Text(task.title)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2, reservesSpace: !dynamicTypeSize.isAccessibilitySize)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .top)
                Text("Created \(HumanTimeFormatter.label(task.createdAt))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1, reservesSpace: !dynamicTypeSize.isAccessibilitySize)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity)
            } else {
                Text("No task is assigned.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2, reservesSpace: !dynamicTypeSize.isAccessibilitySize)
                Text("Created")
                    .font(.caption2)
                    .lineLimit(1, reservesSpace: true)
                    .hidden()
                    .accessibilityHidden(true)
            }

            Text(occupant.counts.nonzeroSummary.isEmpty ? " " : occupant.counts.nonzeroSummary)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1, reservesSpace: !dynamicTypeSize.isAccessibilitySize)
                .truncationMode(.tail)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityHidden(occupant.counts.nonzeroSummary.isEmpty)

            if let record = frequentlyOpenedRecord {
                let unit = record.count == 1 ? "time" : "times"
                Text("Focused \(record.count) \(unit) · last \(HumanTimeFormatter.label(record.lastFocusedAt))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1, reservesSpace: !dynamicTypeSize.isAccessibilitySize)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity)
            } else {
                Text("Focused")
                    .font(.caption2)
                    .lineLimit(1, reservesSpace: true)
                    .hidden()
                    .accessibilityHidden(true)
            }
        }
    }

    private var deskScene: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.primary.opacity(0.025))

            VStack(spacing: 2) {
                HStack {
                    Spacer()
                    monitor
                    Spacer()
                }
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(red: 0.43, green: 0.34, blue: 0.27))
                    .frame(height: 11)
                HStack(spacing: 58) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.secondary.opacity(0.6))
                        .frame(width: 5, height: 17)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.secondary.opacity(0.6))
                        .frame(width: 5, height: 17)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 16)

            PixelCharacterView(look: occupant.card.look, size: CGSize(width: 70, height: 88))
                .offset(y: bobbing && shouldAnimate ? -2 : 0)
                .opacity(occupant.state == .idle || occupant.state == .doneForNow ? 0.88 : 1)
        }
    }

    private var monitor: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(occupant.state == .running && !isDemo
                  ? Color(red: 0.22, green: 0.67, blue: 0.80)
                  : Color.secondary.opacity(0.16))
            .frame(width: 43, height: 28)
            .overlay {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Color.primary.opacity(0.30), lineWidth: 2)
            }
            .overlay {
                if occupant.state == .running && !isDemo {
                    Image(systemName: "terminal")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.secondary.opacity(0.7))
                    .frame(width: 8, height: 5)
                    .offset(y: 5)
            }
            .accessibilityHidden(true)
    }

    private var stateSymbol: String {
        switch occupant.state {
        case .running: "bolt.fill"
        case .blocked: "flag.fill"
        case .review: "eye"
        case .queued: "tray"
        case .doneForNow: "checkmark.circle"
        case .idle: "circle"
        }
    }

    private var stateTint: Color {
        switch occupant.state {
        case .running: .green
        case .blocked: .orange
        case .review: .purple
        case .queued: .blue
        case .doneForNow, .idle: .secondary
        }
    }
}
