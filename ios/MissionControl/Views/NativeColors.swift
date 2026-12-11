import SwiftUI

extension Color {
    init(rgb: UInt32) {
        self.init(
            red: Double((rgb >> 16) & 0xff) / 255,
            green: Double((rgb >> 8) & 0xff) / 255,
            blue: Double(rgb & 0xff) / 255)
    }
}

private enum SemanticStatusTone {
    case live
    case cached
    case offline
    case neutral

    var color: Color {
        switch self {
        case .live: .green
        case .cached: .orange
        case .offline: .red
        case .neutral: .secondary
        }
    }
}

extension ConnectionState {
    var semanticTint: Color {
        statusTone.color
    }

    private var statusTone: SemanticStatusTone {
        switch self {
        case .live: .live
        case .cached: .cached
        case .offline: .offline
        case .simulated: .neutral
        }
    }

    var badgeFill: Color {
        semanticTint.opacity(0.16)
    }
}

extension NativeFeedStatus {
    var semanticTint: Color {
        switch self {
        case .live: SemanticStatusTone.live.color
        case .cached: SemanticStatusTone.cached.color
        case .offline: SemanticStatusTone.offline.color
        case .demo, .capabilityOff: SemanticStatusTone.neutral.color
        }
    }
}

extension EventStreamState {
    var semanticTint: Color {
        switch self {
        case .off: return .clear
        case .live: return SemanticStatusTone.live.color
        case .reconnecting: return SemanticStatusTone.cached.color
        case .checkingRegularly: return SemanticStatusTone.neutral.color
        }
    }
}
