import SwiftUI

struct NativeReservedLineLimit: ViewModifier {
    let lineCount: Int
    let dynamicTypeSize: DynamicTypeSize

    @ViewBuilder
    func body(content: Content) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            content
        } else {
            content.lineLimit(lineCount, reservesSpace: true)
        }
    }
}

extension View {
    func nativeReservedLineLimit(
        _ lineCount: Int,
        dynamicTypeSize: DynamicTypeSize
    ) -> some View {
        modifier(NativeReservedLineLimit(
            lineCount: lineCount,
            dynamicTypeSize: dynamicTypeSize))
    }
}
