import Foundation

/// What an agent is for, in one sentence, and four things to give it.
struct AgentStory: Equatable {
    var purpose: String
    var goodAt: [String]

    static func story(callsign: String?) -> AgentStory? {
        callsign.flatMap { stories[$0] }
    }

    private static let stories: [String: AgentStory] = [
        "cap": AgentStory(
            purpose: "Takes in every request, splits it up and gives each part to the right agent.",
            goodAt: ["Planning work", "Choosing the agent", "Splitting big tasks", "Putting results together"]),
        "thor": AgentStory(
            purpose: "Designs how things should be built on Azure, and says why.",
            goodAt: ["Azure designs", "Landing zones", "Networks and identity", "Reviewing a plan"]),
        "doctorstrange": AgentStory(
            purpose: "Designs how things should be built on AWS, and says why.",
            goodAt: ["AWS designs", "Accounts and access", "Serverless", "Reviewing a plan"]),
        "vision": AgentStory(
            purpose: "Designs how things should be built on Google Cloud, and says why.",
            goodAt: ["Google Cloud designs", "Data and analytics", "Networks", "Reviewing a plan"]),
        "wanda": AgentStory(
            purpose: "Turns a Google Cloud plan into drawings and details people can follow.",
            goodAt: ["Diagrams", "Detailed designs", "Naming and layout", "Explaining a design"]),
        "panther": AgentStory(
            purpose: "Writes the Terraform that builds the cloud the same way every time.",
            goodAt: ["Terraform modules", "Reading a plan", "Backup and restore", "Cleaning up old code"]),
        "antman": AgentStory(
            purpose: "Packs apps into small containers that run anywhere.",
            goodAt: ["Dockerfiles", "Smaller images", "Compose setups", "Container problems"]),
        "spidey": AgentStory(
            purpose: "Keeps the GitHub repositories tidy and their checks running.",
            goodAt: ["Workflows", "Branch rules", "Pull requests", "Releases"]),
        "ironman": AgentStory(
            purpose: "Builds and repairs the Python tools the others depend on.",
            goodAt: ["Python services", "Automation", "Finding bugs", "Tests"]),
        "hulk": AgentStory(
            purpose: "Builds and repairs web apps and tools in TypeScript.",
            goodAt: ["Web apps", "Interfaces", "Finding bugs", "Tests"]),
        "hawkeye": AgentStory(
            purpose: "Reads every change to the infrastructure before it goes in.",
            goodAt: ["Reviewing changes", "Spotting risk", "Checking a plan", "Clear comments"]),
        "fury": AgentStory(
            purpose: "Finds where the cloud money goes and how to spend less of it.",
            goodAt: ["Monthly cost reports", "Budget alerts", "Finding unused resources", "Savings plans"]),
        "widow": AgentStory(
            purpose: "Looks for weak spots in the cloud and says how to close them.",
            goodAt: ["Access reviews", "Security checks", "Closing gaps", "Incident notes"]),
        "xavier": AgentStory(
            purpose: "Decides what is worth writing about, for whom and when.",
            goodAt: ["Content plans", "Topics", "Outlines", "Knowing the reader"]),
        "beast": AgentStory(
            purpose: "Writes the articles, from the first draft to the last.",
            goodAt: ["Articles", "How-to guides", "Explaining hard things", "First drafts"]),
        "cyclops": AgentStory(
            purpose: "Edits every text until it is clear, correct and the right length.",
            goodAt: ["Editing", "Checking facts", "Shortening", "Keeping one voice"]),
        "dazzler": AgentStory(
            purpose: "Turns finished work into posts people want to read.",
            goodAt: ["Launch posts", "Short versions", "Headlines", "Post series"]),
        "forge": AgentStory(
            purpose: "Reads the cloud bill and finds the savings hiding in it.",
            goodAt: ["Spend reviews", "Subscription audits", "Budget alerts", "Savings plans"]),
        "tutor": AgentStory(
            purpose: "Plans the lessons and study tracks, and keeps the deadlines in sight.",
            goodAt: ["Lesson plans", "Study tracks", "Deadline boards", "Teaching notes"]),
        "captainmarvel": AgentStory(
            purpose: "Keeps what the team has learned in order, so it can be found again.",
            goodAt: ["Runbooks", "Sorting notes", "Finding past answers", "Handovers"]),
        "watcher": AgentStory(
            purpose: "Is Hermes itself: takes what you ask it directly and can start the others.",
            goodAt: ["Mixed small jobs", "Starting other agents", "Answering questions", "Looking things up"]),
    ]
}

/// How an agent has done so far. Nil means the board doesn't report it.
struct AgentRecord: Equatable {
    var finished: Int?
    var failed: Int?
    var minutesPerTask: Int?

    static func derive(card: AgentRosterCard, tasks: [HermesRequest], pressure: NativePressureSnapshot?) -> AgentRecord {
        let done = Set(tasks.filter { $0.status == .done }.map(\.id))
        let working = (pressure?.tasks ?? []).compactMap { time -> Double? in
            guard let id = time.taskID, done.contains(id),
                  let seconds = time.seconds(in: [.running]), seconds >= 1 else { return nil }
            return seconds
        }
        let minutes = working.isEmpty
            ? nil
            : max(1, Int((working.reduce(0, +) / Double(working.count) / 60).rounded()))
        return AgentRecord(finished: card.doneCount, failed: card.failedCount, minutesPerTask: minutes)
    }
}

extension BoardPageModel {
    /// The tasks of one agent, split into what is open and what is finished.
    func tasks(of agent: String) -> (waiting: [WaitingTask], open: [BoardLine], finished: [BoardLine]) {
        func isTheirs(_ task: HermesRequest) -> Bool {
            AgentRoster.canonicalAssignee(task.assignee).caseInsensitiveCompare(agent) == .orderedSame
        }
        return (
            needsYou.filter { isTheirs($0.task) },
            (working + nextUp).filter { isTheirs($0.task) },
            (finishedToday + finishedEarlier).filter { isTheirs($0.task) })
    }
}
