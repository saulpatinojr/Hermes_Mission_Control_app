import SwiftUI

/// One search over tasks, documents and agents.
struct SearchPage: View {
    private enum Scope: Hashable { case everything, tasks, documents, agents }

    @EnvironmentObject private var state: AppState
    @State private var query = ""
    @State private var scope = Scope.everything
    @FocusState private var isTyping: Bool

    private static let shownPerSection = 5

    var body: some View {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let tasks = PageSearch.tasks(trimmed, in: state.requests)
        let documents = trimmed.isEmpty ? [] : state.documentRows().filter { $0.matches(trimmed) }
        let agents = PageSearch.agents(trimmed, in: state.rosterScreenModel().cards)
        let total = tasks.count + documents.count + agents.count
        ControlRoomPage {
            VStack(alignment: .leading, spacing: 12) {
                PageSearchField(prompt: "Search everything", text: $query)
                    .focused($isTyping)
                if !trimmed.isEmpty {
                    FilterChips(
                        choices: [
                            FilterChoice(value: .everything, label: "Everything \(total)"),
                            FilterChoice(value: .tasks, label: "Tasks \(tasks.count)"),
                            FilterChoice(value: .documents, label: "Documents \(documents.count)"),
                            FilterChoice(value: .agents, label: "Agents \(agents.count)"),
                        ],
                        selection: $scope)
                }
            }
            if trimmed.isEmpty {
                PanelText(
                    "Type a word from a task, a document or an agent’s job. “Backup”, for example, finds all three.",
                    isQuiet: true)
            } else if isEmpty(tasks: tasks.count, documents: documents.count, agents: agents.count) {
                PanelText("Nothing has “\(trimmed)” in it here.", isQuiet: true)
            } else {
                if scope == .everything || scope == .tasks, !tasks.isEmpty {
                    taskSection(tasks)
                }
                if scope == .everything || scope == .documents, !documents.isEmpty {
                    PageSection("Documents", note: "\(documents.count)") {
                        PanelRows(limited(documents, for: .documents)) { DocumentRowLink(row: $0) }
                        more(documents.count, scope: .documents)
                    }
                }
                if scope == .everything || scope == .agents, !agents.isEmpty {
                    agentSection(agents, query: trimmed)
                }
            }
            if !trimmed.isEmpty, state.outputsNextBefore != nil, scope == .everything || scope == .documents {
                Text("This looks through the newest \(state.boardOutputs.count) documents. Older ones are under Documents.")
                    .font(.footnote)
                    .foregroundStyle(ControlRoomColor.secondaryInk)
                    .padding(.horizontal, 6)
            }
        }
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            isTyping = true
            await state.loadBoardOutputs()
            await state.loadAgents()
        }
    }

    private func isEmpty(tasks: Int, documents: Int, agents: Int) -> Bool {
        switch scope {
        case .everything: tasks + documents + agents == 0
        case .tasks: tasks == 0
        case .documents: documents == 0
        case .agents: agents == 0
        }
    }

    private func limited<Item>(_ items: [Item], for own: Scope) -> [Item] {
        scope == own ? items : Array(items.prefix(Self.shownPerSection))
    }

    @ViewBuilder
    private func more(_ count: Int, scope own: Scope) -> some View {
        if scope == .everything, count > Self.shownPerSection {
            Button("Show all \(count)") { scope = own }
                .buttonStyle(PanelButtonStyle())
        }
    }

    private func taskSection(_ tasks: [HermesRequest]) -> some View {
        let board = state.boardPageModel()
        return PageSection("Tasks", note: "\(tasks.count)") {
            PanelRows(limited(tasks, for: .tasks)) { task in
                NavigationLink {
                    RequestDetailView(task: task)
                } label: {
                    TaskRow(task: task, words: board.words(for: task))
                }
                .buttonStyle(.plain)
            }
            more(tasks.count, scope: .tasks)
        }
    }

    private func agentSection(_ agents: [AgentRosterCard], query: String) -> some View {
        PageSection("Agents", note: "\(agents.count)") {
            PanelRows(limited(agents, for: .agents)) { card in
                NavigationLink {
                    AgentPage(card: card)
                } label: {
                    HStack(spacing: 11) {
                        RobotView(look: card.look, cell: 2, headOnly: true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(card.callsign.map(NativeHumanCopy.agentDisplayName) ?? card.displayName)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(ControlRoomColor.ink)
                            Text(PageSearch.agentWords(card, query: query))
                                .font(.footnote)
                                .foregroundStyle(ControlRoomColor.secondaryInk)
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        PanelChevron()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            more(agents.count, scope: .agents)
        }
    }
}

/// Looks like the search field and opens the search page.
struct SearchLink: View {
    var body: some View {
        NavigationLink {
            SearchPage()
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .accessibilityHidden(true)
                Text("Search everything")
                Spacer(minLength: 0)
            }
            .foregroundStyle(ControlRoomColor.secondaryInk)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(ControlRoomColor.panel, in: Capsule())
            .contentShape(Capsule())
            .padding(.horizontal, 6)
        }
        .buttonStyle(.plain)
    }
}
