import SwiftUI
import XCTest
@testable import MissionControl

final class ControlRoomTests: XCTestCase {
    // MARK: Robots

    func testEveryAgentOnTheRosterHasItsOwnRobot() {
        for profile in AgentRoster.profiles {
            XCTAssertEqual(profile.look.robotID, profile.callsign)
            XCTAssertNotNil(RobotArtData.robot(profile.callsign), profile.callsign)
        }
    }

    func testEveryAgentHasAShortJobOfItsOwn() {
        let jobs = AgentRoster.profiles.map(\.job)
        XCTAssertEqual(Set(jobs).count, jobs.count)
        for profile in AgentRoster.profiles {
            XCTAssertEqual(profile.job.split(separator: " ").count, 2, profile.callsign)
            XCTAssertEqual(LivingOfficeCopy.roleLabel(profile.source), profile.job)
        }
    }

    /// Agents must be told apart by shape, not only by color.
    func testNoTwoAgentsShareASilhouette() {
        func outline(_ art: PixelArt) -> [[Int]] {
            var cells: [[Int]] = []
            for run in art.runs {
                for x in run.x..<(run.x + run.length) { cells.append([run.y, x]) }
            }
            return cells.sorted { $0[0] == $1[0] ? $0[1] < $1[1] : $0[0] < $1[0] }
        }
        var seen: [String: [[Int]]] = [:]
        for profile in AgentRoster.profiles {
            let shape = outline(profile.look.art.body)
            for (callsign, other) in seen {
                XCTAssertNotEqual(shape, other, "\(profile.callsign) and \(callsign)")
            }
            seen[profile.callsign] = shape
        }
    }

    func testEveryRobotHasTheSameSizeAndEyesForEveryMood() throws {
        let known = AgentRoster.profiles.map(\.callsign)
        let plain = (0..<RobotArtData.plainCount).map { "plain\($0)" }
        let size = RobotArtData.plain0.body
        for id in known + plain {
            let robot = try XCTUnwrap(RobotArtData.robot(id), id)
            XCTAssertEqual(robot.body.width, size.width, id)
            XCTAssertEqual(robot.body.height, size.height, id)
            XCTAssertFalse(robot.deskItem.runs.isEmpty, id)
            for mood in RobotMood.allCases {
                let eyes = robot.eyes(for: mood)
                XCTAssertFalse(eyes.isEmpty, "\(id), \(mood)")
                for eye in eyes {
                    XCTAssertEqual(eye.count, 2, id)
                    XCTAssertTrue((0..<robot.body.width).contains(eye[0]), id)
                    XCTAssertTrue((0..<RobotView.headRows).contains(eye[1]), id)
                }
            }
        }
    }

    func testUnknownAgentsKeepOnePlainRobot() {
        let look = AgentRoster.fallbackLook(for: "new-agent")
        XCTAssertEqual(look, AgentRoster.fallbackLook(for: "new-agent"))
        XCTAssertTrue(look.robotID.hasPrefix("plain"))
        XCTAssertNotNil(RobotArtData.robot(look.robotID))
    }

    func testPixelArtJoinsNeighborsAndSkipsClearCells() {
        let art = PixelArt(palette: [0x111111, 0x222222], rows: ["aab.", ".bb?"])
        XCTAssertEqual(art.width, 4)
        XCTAssertEqual(art.height, 2)
        XCTAssertEqual(art.runs, [
            .init(x: 0, y: 0, length: 2, color: 0x111111),
            .init(x: 2, y: 0, length: 1, color: 0x222222),
            .init(x: 1, y: 1, length: 2, color: 0x222222),
        ])
    }

    // MARK: Words

    func testNamesReadAsNames() {
        XCTAssertEqual(NativeHumanCopy.agentDisplayName("captainmarvel"), "Captain Marvel")
        XCTAssertEqual(NativeHumanCopy.agentDisplayName("doctorstrange"), "Doctor Strange")
        XCTAssertEqual(NativeHumanCopy.assigneeDisplayName("python-distinguished-engineer"), "Iron Man")
        XCTAssertEqual(NativeHumanCopy.assigneeDisplayName("antman"), "Ant-Man")
        XCTAssertEqual(NativeHumanCopy.assigneeDisplayName("new-agent"), "new-agent")
        XCTAssertEqual(NativeHumanCopy.sentenceCase("UP TO DATE"), "Up to date")
    }

    func testTheNeedsYouStripNamesTheFirstTwoAndCountsTheRest() {
        let tasks = Self.requests.filter { $0.status == .blocked || $0.status == .review }
            + [Self.request("x", "Sort the inbox", .review, "unassigned", hoursAgo: 1)]

        XCTAssertEqual(OfficeNeedsYouCopy.title(count: 1), "1 task needs you")
        XCTAssertEqual(OfficeNeedsYouCopy.title(count: 3), "3 tasks need you")
        XCTAssertEqual(
            OfficeNeedsYouCopy.detail(tasks: tasks, approvalRequiredTaskIDs: []),
            "Iron Man is stuck. Fury needs a review. And 1 more.")
        XCTAssertEqual(
            OfficeNeedsYouCopy.detail(tasks: [tasks[0]], approvalRequiredTaskIDs: [tasks[0].id]),
            "Iron Man needs your approval.")
        XCTAssertEqual(
            OfficeNeedsYouCopy.detail(tasks: [tasks[2]], approvalRequiredTaskIDs: []),
            "A task needs a review.")
    }

    func testTheWallScreenStaysOnTheWallAtEveryWidth() {
        for width in stride(from: CGFloat(320), through: 1366, by: 7) {
            let columns = Int(width / 3)
            let screen = ControlRoomWall.screenColumns(width: width)
            XCTAssertGreaterThanOrEqual(screen.lowerBound, 0, "\(width)")
            XCTAssertLessThanOrEqual(screen.upperBound, columns, "\(width)")
            XCTAssertGreaterThanOrEqual(screen.count, 60, "\(width)")
        }
    }

    // MARK: Pictures

    /// These draw the screens and keep the pictures in the test results, so a
    /// change of look can be reviewed without a device.
    @MainActor
    func testDrawTheOfficeWithTheWholeRoster() throws {
        let model = Self.officeModel()
        let state = AppState()
        for scheme in [ColorScheme.light, .dark] {
            let office = VStack(spacing: 0) {
                OfficeNeedsYouStrip(
                    title: OfficeNeedsYouCopy.title(count: model.pulse.waitingTasks.count),
                    detail: OfficeNeedsYouCopy.detail(
                        tasks: model.pulse.waitingTasks,
                        approvalRequiredTaskIDs: []),
                    action: {})
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .background(ControlRoomColor.page)
                ControlRoomWall(
                    title: "Right now",
                    note: "Checked just now",
                    workload: model.workload,
                    onSelect: { _ in })
                VStack(alignment: .leading, spacing: 26) {
                    Self.floor(model, isListMode: false)
                    LivingOfficeLatestPanels(
                        pulse: model.pulse,
                        documentTitlesByOutputKey: model.documentTitlesByOutputKey,
                        onSelectDocument: { _ in })
                }
                .padding(14)
                .background(ControlRoomFloor())
            }
            .environmentObject(state)
            try draw(office, name: "office-\(scheme)", size: CGSize(width: 393, height: 1900), scheme: scheme)
        }

        let list = Self.floor(model, isListMode: true)
            .padding(14)
            .background(ControlRoomFloor())
        try draw(list, name: "office-list", size: CGSize(width: 393, height: 1900), scheme: .light)

        let largeText = VStack(spacing: 0) {
            ControlRoomWall(
                title: "Right now",
                note: "Checked just now",
                workload: model.workload,
                onSelect: { _ in })
            Self.floor(model, isListMode: false)
                .padding(14)
                .background(ControlRoomFloor())
        }
        .environment(\.dynamicTypeSize, .accessibility2)
        try draw(largeText, name: "office-large-text", size: CGSize(width: 393, height: 2400), scheme: .light)
    }

    @MainActor
    func testDrawTheOfficeAndOverviewScreens() throws {
        let state = AppState()
        for scheme in [ColorScheme.light, .dark] {
            try draw(
                RootView().environmentObject(state),
                name: "screen-root-\(scheme)",
                size: CGSize(width: 393, height: 852),
                scheme: scheme)
            try draw(
                LivingOfficeView().environmentObject(state),
                name: "screen-office-\(scheme)",
                size: CGSize(width: 393, height: 1200),
                scheme: scheme)
            try draw(
                NavigationStack { InsightsView() }.environmentObject(state),
                name: "screen-overview-\(scheme)",
                size: CGSize(width: 393, height: 1900),
                scheme: scheme)
        }
        let counts = NativeInsights.statusCounts(Self.requests)
        let workload = NativeInsights.workload(Self.requests)
        let rows = VStack(spacing: 20) {
            TaskProgressScreen(counts: counts)
            TaskProgressScreen(counts: [.todo: 24, .running: 6, .blocked: 1, .done: 210])
            VStack(spacing: 0) {
                ForEach(workload) { AgentWorkRow(row: $0) }
            }
            .controlRoomPanel()
        }
        .padding(14)
        .background(ControlRoomColor.floor)
        try draw(rows, name: "overview-rows", size: CGSize(width: 393, height: 1100), scheme: .light)
    }

    @MainActor
    private func draw<Content: View>(
        _ view: Content,
        name: String,
        size: CGSize,
        scheme: ColorScheme
    ) throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        let host = UIHostingController(
            rootView: view.frame(width: size.width, height: size.height, alignment: .top))
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        // Let the first load of the sample data and the layout settle.
        RunLoop.main.run(until: Date().addingTimeInterval(1))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        window.rootViewController = nil

        XCTAssertEqual(image.size, size)
        let attachment = XCTAttachment(data: try XCTUnwrap(image.pngData()), uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: Sample data

    @MainActor
    private static func floor(_ model: NativeOfficeScreenModel, isListMode: Bool) -> some View {
        OfficeFloorView(
            model: model,
            isListMode: isListMode,
            focusedOccupantID: nil,
            focusRecord: { _ in nil },
            onSelect: { _ in },
            onNeedsAttention: {},
            onSelectDocument: { _ in },
            onShowInTray: {})
    }

    private static func request(
        _ id: String,
        _ title: String,
        _ status: HermesRequestStatus,
        _ assignee: String,
        hoursAgo: Double
    ) -> HermesRequest {
        HermesRequest(
            id: id,
            title: title,
            body: "Sample task",
            status: status,
            assignee: assignee,
            tenant: "sample",
            createdAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-hoursAgo * 3_600)))
    }

    private static let requests: [HermesRequest] = [
        request("1", "Plan this week’s board", .running, "cap", hoursAgo: 2),
        request("2", "Check the network policies", .running, "thor", hoursAgo: 0.7),
        request("3", "Fix the nightly export", .blocked, "ironman", hoursAgo: 26),
        request("4", "Read the storage change", .running, "hawkeye", hoursAgo: 1),
        request("5", "Monthly cost summary", .review, "fury", hoursAgo: 5),
        request("6", "Draft the backup article", .running, "beast", hoursAgo: 3),
        request("7", "Write three launch posts", .ready, "dazzler", hoursAgo: 1),
        request("8", "Name the release", .todo, "unassigned", hoursAgo: 8),
        request("9", "Check the network diagram", .todo, "thor", hoursAgo: 4),
        request("10", "Clean up old branches", .done, "spidey", hoursAgo: 30),
    ]

    private static func officeModel() -> NativeOfficeScreenModel {
        let outputs = [
            HermesOutput(
                id: "draft", taskId: "6", runId: nil, title: "backup-article.md",
                producingAgent: "beast", status: .draft, kind: .file,
                contentType: "text/markdown", size: 1200, createdAt: requests[5].createdAt,
                available: true),
        ]
        return NativeOfficeScreenModel.derive(
            roster: AgentRosterScreenModel.derive(agents: [], requests: requests, isDemo: false),
            requests: requests,
            events: [],
            outputs: outputs,
            eventsLoaded: true,
            outputsLoaded: true,
            outputsAllowed: true,
            isDemo: false)
    }
}
