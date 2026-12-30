import SwiftUI

extension Color {
    init(rgb: UInt32) {
        self.init(
            red: Double((rgb >> 16) & 0xff) / 255,
            green: Double((rgb >> 8) & 0xff) / 255,
            blue: Double(rgb & 0xff) / 255)
    }
}

extension NativeStatusTone {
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

    private var statusTone: NativeStatusTone {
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
        case .live: NativeStatusTone.live.color
        case .cached: NativeStatusTone.cached.color
        case .offline: NativeStatusTone.offline.color
        case .demo, .capabilityOff: NativeStatusTone.neutral.color
        }
    }
}

extension EventStreamState {
    var semanticTint: Color {
        switch self {
        case .off: return .clear
        case .live: return NativeStatusTone.live.color
        case .reconnecting: return NativeStatusTone.cached.color
        case .connecting, .checkingRegularly: return NativeStatusTone.neutral.color
        }
    }
}
