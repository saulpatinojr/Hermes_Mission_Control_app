import SwiftUI
import XCTest
@testable import MissionControl

/// Overview stacks these rows in one section, so every line of every row has
/// to start at the same edge, however long its message is. The tests render
/// the rows and measure where the text starts.
@MainActor
final class FeedStatusRowTests: XCTestCase {
    /// Letters leave slightly different gaps before their first stroke.
    private let tolerance: CGFloat = 3
    private let width: CGFloat = 340
    private let scale: CGFloat = 2

    private let names = ["Work board", "Agents", "Recent activity"]
    private let statuses: [NativeFeedStatus] = [.live, .cached, .offline, .demo, .capabilityOff]

    func testEveryLineStartsAtTheNamesEdgeForEveryStatus() throws {
        for name in names {
            for status in statuses {
                for fetchedAt in [nil, "2026-12-30T12:00:00Z"] {
                    let row = FeedStatusRow(
                        name: name,
                        feed: NativeFeedState(status: status, fetchedAt: fetchedAt, error: nil))
                    let edges = try lineStartEdges(of: row)
                    let context = "\(name), \(status), fetchedAt \(fetchedAt ?? "none"): \(edges)"

                    XCTAssertGreaterThanOrEqual(edges.count, fetchedAt == nil ? 2 : 3, context)
                    for edge in edges {
                        XCTAssertLessThanOrEqual(edge, tolerance, context)
                    }
                }
            }
        }
    }

    func testEveryLineStartsAtTheNamesEdgeAtAccessibilityTextSizes() throws {
        for status in statuses {
            let row = FeedStatusRow(
                name: "Recent activity",
                feed: NativeFeedState(status: status, fetchedAt: nil, error: nil))
                .environment(\.dynamicTypeSize, .accessibility3)
            let edges = try lineStartEdges(of: row)

            // The status moves to its own line: name, status, message.
            XCTAssertGreaterThanOrEqual(edges.count, 3, "\(status): \(edges)")
            for edge in edges {
                XCTAssertLessThanOrEqual(edge, tolerance * 2, "\(status): \(edges)")
            }
        }
    }

    /// Guards the measurement itself: it must notice a message that starts
    /// away from the name's edge.
    func testTheMeasurementNoticesAMessageThatStartsElsewhere() throws {
        let misaligned = VStack(alignment: .leading, spacing: 3) {
            Text("Work board")
            Text("This section is up to date.")
                .font(.caption)
                .padding(.leading, 60)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        let edges = try lineStartEdges(of: misaligned)

        XCTAssertEqual(edges.count, 2)
        XCTAssertGreaterThan(try XCTUnwrap(edges.last), 50)
    }

    /// The left edge, in points, of each line of text in the rendered view.
    /// Lines are runs of pixel rows that hold any ink.
    private func lineStartEdges<Content: View>(of view: Content) throws -> [CGFloat] {
        let renderer = ImageRenderer(content: view.frame(width: width))
        renderer.scale = scale
        let image = try XCTUnwrap(renderer.cgImage)
        let columns = image.width
        let rows = image.height
        var pixels = [UInt8](repeating: 0, count: columns * rows * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress,
                width: columns,
                height: rows,
                bitsPerComponent: 8,
                bytesPerRow: columns * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        }

        var edges: [CGFloat] = []
        var currentEdge: Int?
        for row in 0..<rows {
            let firstInk = (0..<columns).first { pixels[(row * columns + $0) * 4 + 3] > 40 }
            if let firstInk {
                currentEdge = min(currentEdge ?? firstInk, firstInk)
            } else if let edge = currentEdge {
                edges.append(CGFloat(edge) / scale)
                currentEdge = nil
            }
        }
        if let edge = currentEdge {
            edges.append(CGFloat(edge) / scale)
        }
        return edges
    }
}
