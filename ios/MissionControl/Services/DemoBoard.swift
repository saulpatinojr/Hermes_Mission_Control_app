import Foundation

/// Clearly labeled simulated data for the Demo source. The Demo axis
/// is separate from every saved environment, and every surface that
/// renders this data labels it as demo data.
enum DemoBoard {
    static let environmentName = "Demo"

    static let requests: [HermesRequest] = [
        HermesRequest(
            id: "demo-1042",
            title: "Review the deployment checklist",
            body: "Demo task — simulated data, not a live board.",
            status: .running,
            assignee: "demo-agent",
            tenant: "demo",
            createdAt: "2026-12-01T09:15:00Z"),
        HermesRequest(
            id: "demo-1041",
            title: "Summarize the overnight run",
            body: "Demo task — simulated data, not a live board.",
            status: .review,
            assignee: "demo-agent",
            tenant: "demo",
            createdAt: "2026-12-01T07:40:00Z"),
        HermesRequest(
            id: "demo-1040",
            title: "Prepare the weekly report draft",
            body: "Demo task — simulated data, not a live board.",
            status: .todo,
            assignee: "unassigned",
            tenant: "demo",
            createdAt: "2026-11-30T16:05:00Z"),
        HermesRequest(
            id: "demo-1039",
            title: "Investigate a stalled job",
            body: "Demo task — simulated data, not a live board.",
            status: .blocked,
            assignee: "demo-agent",
            tenant: "demo",
            createdAt: "2026-11-30T11:22:00Z"),
        HermesRequest(
            id: "demo-1038",
            title: "File the acceptance evidence",
            body: "Demo task — simulated data, not a live board.",
            status: .done,
            assignee: "demo-agent",
            tenant: "demo",
            createdAt: "2026-11-29T14:48:00Z"),
    ]

    static let agents: [HermesAgent] = [
        HermesAgent(name: "demo-agent", role: "Coordinator", description: "Sample agent for the local Demo board.", availability: "busy", currentRequestId: "demo-1042", runCount: 8, doneCount: 5, failedCount: 1, lastActive: "2026-12-01T09:15:00Z", reportedState: .working),
        HermesAgent(name: "reviewer", role: "Reviewer", description: "Sample reviewer for Demo activity.", availability: "available", currentRequestId: nil, runCount: 3, doneCount: 3, failedCount: 0, lastActive: "2026-12-01T08:00:00Z"),
    ]

    static func taskDetail(id: String) -> HermesTaskDetail? {
        guard let request = requests.first(where: { $0.id == id }) else { return nil }
        return HermesTaskDetail(
            request: request,
            parents: id == "demo-1042" ? ["demo-1041"] : [],
            children: id == "demo-1041" ? ["demo-1042"] : [],
            result: request.status == .done ? "The sample report was prepared and checked." : nil,
            failureInfo: request.status == .blocked ? "A reviewer must confirm the sample attribution." : nil,
            blockReason: request.status == .blocked ? "review-required: confirm the sample attribution." : nil,
            taskFields: [
                HermesTaskField(label: "Priority", value: id == "demo-1042" ? "High" : "Normal"),
                HermesTaskField(label: "Workspace type", value: "Demo"),
            ],
            commentCount: comments(for: id).count,
            runCount: runs(for: id).count)
    }

    static func comments(for taskID: String) -> [HermesComment] {
        switch taskID {
        case "demo-1042":
            return [
                HermesComment(id: "demo-comment-42", author: "reviewer", body: "The deployment checklist is ready for a final pass.", createdAt: "2026-12-01T09:20:00Z"),
            ]
        case "demo-1039":
            return [
                HermesComment(id: "demo-comment-39", author: "demo-agent", body: "Waiting for confirmation before continuing.", createdAt: "2026-11-30T11:25:00Z"),
            ]
        default:
            return []
        }
    }

    static func runs(for taskID: String) -> [HermesRun] {
        switch taskID {
        case "demo-1042":
            return [
                HermesRun(id: "demo-run-1042", requestId: taskID, status: .running, profile: "demo-agent", startedAt: "2026-12-01T09:15:00Z", finishedAt: nil, summary: "Checking deployment prerequisites.", error: nil),
            ]
        case "demo-1038":
            return [
                HermesRun(id: "demo-run-1038", requestId: taskID, status: .succeeded, profile: "demo-agent", startedAt: "2026-11-29T14:20:00Z", finishedAt: "2026-11-29T14:48:00Z", summary: "Acceptance evidence was filed.", error: nil),
            ]
        case "demo-1039":
            return [
                HermesRun(id: "demo-run-1039", requestId: taskID, status: .failed, profile: "demo-agent", startedAt: "2026-11-30T11:00:00Z", finishedAt: "2026-11-30T11:22:00Z", summary: nil, error: "Awaiting reviewer confirmation."),
            ]
        default:
            return []
        }
    }

    static func taskEvents(for taskID: String) -> [HermesTaskEvent] {
        let request = requests.first { $0.id == taskID }
        guard let request else { return [] }
        var events = [
            HermesTaskEvent(id: "\(taskID)-created", eventId: nil, taskId: taskID, type: "created", actor: request.assignee, message: "Request entered \(request.status.label).", createdAt: request.createdAt, payloadText: ""),
        ]
        events.append(contentsOf: comments(for: taskID).map { comment in
            HermesTaskEvent(id: comment.id, eventId: nil, taskId: taskID, type: "comment", actor: comment.author, message: comment.body, createdAt: comment.createdAt, payloadText: "")
        })
        events.append(contentsOf: runs(for: taskID).map { run in
            HermesTaskEvent(id: "\(run.id)-started", eventId: nil, taskId: taskID, type: "run_started", actor: run.profile ?? request.assignee, message: "Run \(run.id) started.", createdAt: run.startedAt, payloadText: "")
        })
        return events.sorted { $0.createdAt > $1.createdAt }
    }

    static let outputs: [HermesOutput] = [
        HermesOutput(id: "demo-output-1", taskId: "demo-1042", runId: "demo-run-1042", title: "deployment-checklist.txt", producingAgent: "demo-agent", status: .draft, kind: .text, contentType: "text/plain", size: 1240, createdAt: "2026-12-01T09:21:00Z", available: true),
        HermesOutput(id: "demo-output-2", taskId: "demo-1038", runId: "demo-run-1038", title: "acceptance-evidence.pdf", producingAgent: "demo-agent", status: .ready, kind: .file, contentType: "application/pdf", size: 48210, createdAt: "2026-11-29T14:48:00Z", available: true),
        HermesOutput(id: "demo-output-3", taskId: "demo-1039", runId: nil, title: "review-note.md", producingAgent: "demo-agent", status: .draft, kind: .attachment, contentType: "text/markdown", size: 860, createdAt: "2026-11-30T11:22:00Z", available: false),
    ]

    static func taskOutputs(for taskID: String) -> [HermesOutput] {
        outputs.filter { $0.taskId == taskID }
    }

    static func outputContent(taskID: String, outputID: String) -> HermesOutputContent {
        guard let output = outputs.first(where: { $0.taskId == taskID && $0.id == outputID }) else {
            return HermesOutputContent(content: nil, preview: nil, truncated: false, previewTruncated: false, metadataOnly: false, missing: true)
        }
        guard output.available else {
            return HermesOutputContent(content: nil, preview: nil, truncated: false, previewTruncated: false, metadataOnly: false, missing: true)
        }
        if output.contentType == "application/pdf" {
            return HermesOutputContent(content: nil, preview: nil, truncated: false, previewTruncated: false, metadataOnly: true, missing: false)
        }
        let text = output.id == "demo-output-1"
            ? "Deployment prerequisites checked. The sample service is ready for review."
            : "Acceptance evidence recorded for the sample request."
        return HermesOutputContent(content: text, preview: text, truncated: false, previewTruncated: false, metadataOnly: false, missing: false)
    }

    static let boardEvents: [HermesBoardEvent] = [
        HermesBoardEvent(eventId: 120, taskId: "demo-1038", taskTitle: "File the acceptance evidence", taskStatus: "done", type: "completed", actor: "demo-agent", message: "Acceptance evidence was filed.", createdAt: "2026-12-01T09:30:00Z", payloadText: ""),
        HermesBoardEvent(eventId: 119, taskId: "demo-1039", taskTitle: "Investigate a stalled job", taskStatus: "blocked", type: "gave_up", actor: "demo-agent", message: "The sample attempt ended after a terminal failure.", createdAt: "2026-12-01T09:25:00Z", payloadText: ""),
        HermesBoardEvent(eventId: 118, taskId: "demo-1039", taskTitle: "Investigate a stalled job", taskStatus: "blocked", type: "blocked", actor: "demo-agent", message: "Waiting on a reviewer.", createdAt: "2026-12-01T09:22:00Z", payloadText: ""),
        HermesBoardEvent(eventId: 117, taskId: "demo-1039", taskTitle: "Investigate a stalled job", taskStatus: "blocked", type: "blocked", actor: "demo-agent", message: "Review is needed.", createdAt: "2026-12-01T09:20:00Z", payloadText: "{\"reason\":\"review-required: confirm the attribution\"}"),
        HermesBoardEvent(eventId: 116, taskId: "demo-1042", taskTitle: "Review the deployment checklist", taskStatus: "running", type: "crashed", actor: "demo-agent", message: "A sample run crashed and may be retried.", createdAt: "2026-12-01T09:18:00Z", payloadText: ""),
        HermesBoardEvent(eventId: 115, taskId: "demo-1042", taskTitle: "Review the deployment checklist", taskStatus: "running", type: "heartbeat", actor: "demo-agent", message: "Worker heartbeat received.", createdAt: "2026-12-01T09:16:00Z", payloadText: ""),
        HermesBoardEvent(eventId: 114, taskId: "demo-1041", taskTitle: "Summarize the overnight run", taskStatus: "review", type: "rate_limited", actor: "demo-agent", message: "Worker was rate limited.", createdAt: "2026-12-01T09:14:00Z", payloadText: ""),
        HermesBoardEvent(eventId: 113, taskId: "demo-1041", taskTitle: "Summarize the overnight run", taskStatus: "review", type: "spawned", actor: "demo-agent", message: "Worker was spawned.", createdAt: "2026-12-01T09:12:00Z", payloadText: ""),
    ]
}
