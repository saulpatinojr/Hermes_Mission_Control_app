import Foundation

/// Which robot an agent gets. The drawings themselves are in `RobotArtData`,
/// which `scripts/generate-agent-pictures.py` writes.
struct PixelCharacterLook: Equatable {
    var robotID: String

    var art: RobotArt {
        RobotArtData.robot(robotID) ?? RobotArtData.plain0
    }
}

/// A small drawing made of colored cells. Neighbors with the same color are
/// joined into runs once, so drawing it again is cheap.
struct PixelArt {
    struct Run: Equatable {
        let x: Int
        let y: Int
        let length: Int
        let color: UInt32
    }

    let width: Int
    let height: Int
    let runs: [Run]

    /// Each character in `rows` names a palette color, "a" being the first
    /// and "." being clear.
    init(palette: [UInt32], rows: [String]) {
        width = rows.map(\.count).max() ?? 0
        height = rows.count
        var runs: [Run] = []
        for (y, row) in rows.enumerated() {
            var start = 0
            var current: UInt32?
            var x = 0
            for character in row {
                let color = Self.color(for: character, in: palette)
                if color != current {
                    if let current {
                        runs.append(Run(x: start, y: y, length: x - start, color: current))
                    }
                    start = x
                    current = color
                }
                x += 1
            }
            if let current {
                runs.append(Run(x: start, y: y, length: x - start, color: current))
            }
        }
        self.runs = runs
    }

    private static let keys = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")

    private static func color(for character: Character, in palette: [UInt32]) -> UInt32? {
        guard let index = keys.firstIndex(of: character), palette.indices.contains(index) else {
            return nil
        }
        return palette[index]
    }
}

/// What a robot's eyes say about its agent.
enum RobotMood: CaseIterable, Equatable {
    case awake
    case looking
    case resting
    case stuck
}

struct RobotArt {
    /// The body with an empty face, holding the tool of its job; the mood
    /// adds the eyes.
    let body: PixelArt
    let eyeColor: UInt32
    let awake: [[Int]]
    let looking: [[Int]]
    let resting: [[Int]]
    let stuck: [[Int]]
    /// What the robot keeps on its desk.
    let deskItem: PixelArt

    /// The cells to light up, each as x and y on the body's grid.
    func eyes(for mood: RobotMood) -> [[Int]] {
        switch mood {
        case .awake: awake
        case .looking: looking
        case .resting: resting
        case .stuck: stuck
        }
    }
}

extension LivingOfficeState {
    /// The eyes are open while working, look aside while waiting, close
    /// while resting and cross when stuck.
    var robotMood: RobotMood {
        switch self {
        case .running: .awake
        case .blocked: .stuck
        case .review, .queued: .looking
        case .doneForNow, .idle: .resting
        }
    }

    /// The short words under a desk. `label` says the same at more length.
    var deskLabel: String {
        switch self {
        case .running: "Working"
        case .blocked: "Stuck"
        case .review: "Waiting for review"
        case .queued: "Ready or waiting"
        case .doneForNow: "Done for now"
        case .idle: "Nothing assigned"
        }
    }
}

/// The line under "2 tasks need you" on the Office.
enum OfficeNeedsYouCopy {
    static func title(count: Int) -> String {
        count == 1 ? "1 task needs you" : "\(count) tasks need you"
    }

    static func detail(tasks: [HermesRequest], approvalRequiredTaskIDs: Set<String>) -> String {
        let sentences = tasks.prefix(2).map { task -> String in
            let name = NativeHumanCopy.assigneeDisplayName(task.assignee)
            let isUnassigned = AgentRoster.canonicalAssignee(task.assignee) == "unassigned"
            if approvalRequiredTaskIDs.contains(task.id) {
                return isUnassigned ? "A task needs your approval." : "\(name) needs your approval."
            }
            if task.status == .review {
                return isUnassigned ? "A task needs a review." : "\(name) needs a review."
            }
            return isUnassigned ? "A task is stuck." : "\(name) is stuck."
        }
        let remaining = tasks.count - sentences.count
        let more = remaining > 0 ? ["And \(remaining) more."] : []
        return (sentences + more).joined(separator: " ")
    }
}
