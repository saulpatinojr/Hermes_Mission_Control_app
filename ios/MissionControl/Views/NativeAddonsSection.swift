import SwiftUI

struct NativeAddonsSection: View {
    @EnvironmentObject private var state: AppState

    @ViewBuilder
    var body: some View {
        if state.source != .demo {
            Section("Installed tools") {
                sectionContent
            }
        }
    }

    @ViewBuilder
    private var sectionContent: some View {
        switch state.addonsLoadState {
        case .idle:
            Text("Check which tools the connection reports as installed.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Check installed tools") {
                Task { await state.loadAddons() }
            }
        case .loading:
            ProgressView("Checking installed tools…")
        case .loaded:
            loadedContent
        case .unavailable, .failed:
            if let message = state.addonsMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Try again") {
                Task { await state.loadAddons(forceRefresh: true) }
            }
        case .unsupported:
            Text(state.addonsMessage ?? "Installed tool details aren’t available.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .unauthorized:
            Text(state.addonsMessage ?? "The connection didn’t allow these details.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Try again") {
                Task { await state.loadAddons(forceRefresh: true) }
            }
        }
    }

    @ViewBuilder
    private var loadedContent: some View {
        if let snapshot = state.addonsSnapshot {
            if snapshot.sourceIsUnknown {
                Text("The connection couldn’t confirm which tools are installed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let count = snapshot.unverifiedPresentCount {
                    Text("Other items seen but not verified: \(count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(snapshot.officialInstalledAddons) { addon in
                    addonRow(addon)
                }
                if snapshot.officialInstalledAddons.isEmpty {
                    Text("No official tools were reported as installed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let count = snapshot.unverifiedPresentCount {
                    Text("Other items seen but not verified: \(count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !snapshot.officialInstalledAddons.isEmpty {
                    Text("The connection reports these tools are installed. It doesn’t tell us whether they’re turned on.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let fetchedAt = state.addonsFetchedAt {
                Text("Checked \(HumanTimeFormatter.label(fetchedAt))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Button("Refresh installed tools") {
                Task { await state.loadAddons(forceRefresh: true) }
            }
        } else {
            Text("Installed tool details aren’t available.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func addonRow(_ addon: NativeAddon) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(addon.displayName ?? "Name not reported")
                .font(.subheadline.bold())
            let details = [
                addon.kind,
                addon.version.map { "Version \($0)" },
            ].compactMap { $0 }
            if !details.isEmpty {
                Text(details.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let description = addon.description {
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}
