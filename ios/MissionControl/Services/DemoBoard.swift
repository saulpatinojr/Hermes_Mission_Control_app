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
}
