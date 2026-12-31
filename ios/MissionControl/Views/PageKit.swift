import SwiftUI

/// The floor every page stands on: one column of panels, not too wide on iPad.
struct ControlRoomPage<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                content
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(ControlRoomColor.floor)
    }
}

/// A heading on the floor and what belongs under it.
struct PageSection<Content: View>: View {
    private let title: String
    private let note: String?
    private let content: Content

    init(_ title: String, note: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.note = note
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ControlRoomHeading(title: title, note: note)
                .padding(.horizontal, 6)
            content
        }
    }
}

/// Rows on one panel, with a line between them.
struct PanelRows<Item: Identifiable, Row: View>: View {
    private let items: [Item]
    private let row: (Item) -> Row

    init(_ items: [Item], @ViewBuilder row: @escaping (Item) -> Row) {
        self.items = items
        self.row = row
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                if item.id != items.first?.id { PanelDivider() }
                row(item)
            }
        }
        .controlRoomPanel()
    }
}

/// Words on a panel: a paragraph, or a plain line when there is nothing else.
struct PanelText: View {
    let text: String
    var isQuiet = false

    init(_ text: String, isQuiet: Bool = false) {
        self.text = text
        self.isQuiet = isQuiet
    }

    var body: some View {
        Text(text)
            .font(isQuiet ? .subheadline : .body)
            .foregroundStyle(isQuiet ? ControlRoomColor.secondaryInk : ControlRoomColor.ink)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .controlRoomPanel()
    }
}

/// The square buttons on a panel. One of a group is the main one.
struct PanelButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var isMain = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.bold())
            .multilineTextAlignment(.center)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(isMain ? ControlRoomColor.onAccent : ControlRoomColor.ink)
            .background(isMain ? ControlRoomColor.accent : ControlRoomColor.panel)
            .overlay {
                Rectangle().strokeBorder(
                    isMain ? ControlRoomColor.accent : ControlRoomColor.panelLine,
                    lineWidth: 2)
            }
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

/// Buttons side by side; under each other when the text is very large.
struct PanelButtonRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        layout { content }
    }
}

struct FilterChoice<Value: Hashable>: Identifiable {
    var value: Value
    var label: String
    var id: Value { value }
}

/// Round choices above a list. Exactly one is on.
struct FilterChips<Value: Hashable>: View {
    let choices: [FilterChoice<Value>]
    @Binding var selection: Value

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(choices) { choice in
                    let isOn = choice.value == selection
                    Button {
                        selection = choice.value
                    } label: {
                        Text(choice.label)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .foregroundStyle(isOn ? ControlRoomColor.panel : ControlRoomColor.ink)
                            .background(isOn ? ControlRoomColor.ink : ControlRoomColor.panel, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            .padding(.horizontal, 6)
        }
        .scrollIndicators(.hidden)
    }
}

/// The round search field at the top of a page.
struct PageSearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(ControlRoomColor.secondaryInk)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .foregroundStyle(ControlRoomColor.ink)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(ControlRoomColor.secondaryInk)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear the search")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .background(ControlRoomColor.panel, in: Capsule())
        .padding(.horizontal, 6)
    }
}

/// A task in a list: whose it is, how it is going, what it is.
struct TaskRow: View {
    let task: HermesRequest
    var tag: String?
    var tone: WorkTone?
    let words: String
    var showsChevron = true

    var body: some View {
        HStack(alignment: .center, spacing: 11) {
            RobotView(
                look: AgentRoster.look(forAssignee: task.assignee),
                mood: tone == .review ? .looking : task.status.robotMood,
                cell: 2,
                headOnly: true)
            VStack(alignment: .leading, spacing: 2) {
                WorkTag(tag ?? task.status.label, tone: tone ?? task.status.tone)
                Text(task.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(ControlRoomColor.ink)
                Text(words)
                    .font(.footnote)
                    .foregroundStyle(ControlRoomColor.secondaryInk)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if showsChevron { PanelChevron() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// A short message from the board: what went through, or what didn't.
struct PageNotice: View {
    let text: String
    var isProblem = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isProblem ? ControlRoomColor.stuck : ControlRoomColor.working)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(ControlRoomColor.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ControlRoomColor.noticeFill, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(ControlRoomColor.noticeLine, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }
}

extension WaitingTask.Kind {
    var tone: WorkTone {
        switch self {
        case .review: .review
        case .stuck: .stuck
        }
    }
}

extension TaskTimeModel.Part {
    var tone: WorkTone {
        switch self {
        case .waitingToStart: .ready
        case .working: .working
        case .stuck: .stuck
        case .waitingForYou: .review
        }
    }
}

extension TaskHappening.Tone {
    var workTone: WorkTone {
        switch self {
        case .ready: .ready
        case .working: .working
        case .stuck: .stuck
        case .review: .review
        case .quiet: .quiet
        }
    }
}
