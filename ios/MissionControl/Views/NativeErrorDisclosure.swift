import SwiftUI

struct NativeErrorDisclosure: View {
    let summary: String
    let details: String
    var isError = true

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(summary)
                .foregroundStyle(isError ? Color.red : Color.primary)
            DisclosureGroup("Details") {
                Text(details)
                    .font(.caption2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
    }
}
