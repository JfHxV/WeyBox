import SwiftUI

/// 放在 List 最上面的一个 1pt 高的「哨兵」：它可见 = 列表在最顶部
struct TopSentinel: View {
    @Binding var atTop: Bool

    var body: some View {
        Color.clear
            .frame(height: 1)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .onAppear { atTop = true }
            .onDisappear { atTop = false }
    }
}

/// 在列表顶部继续往下拖 = 全量刷新。
/// 系统的下拉刷新（.refreshable）在手表上不一定会触发，所以再加一个拖动手势兜底；
/// 只有「这次拖动开始时列表就在顶部」才算，免得普通地往上滚动到顶部时误触发。
private struct PullToRefreshFallback: ViewModifier {
    @Binding var atTop: Bool
    let action: () async -> Void
    @State private var dragStartedAtTop: Bool?

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 30)
                .onChanged { _ in
                    if dragStartedAtTop == nil { dragStartedAtTop = atTop }
                }
                .onEnded { value in
                    if dragStartedAtTop == true, value.translation.height > 60 {
                        Task { await action() }
                    }
                    dragStartedAtTop = nil
                }
        )
    }
}

extension View {
    func pullToRefreshFallback(atTop: Binding<Bool>, action: @escaping () async -> Void) -> some View {
        modifier(PullToRefreshFallback(atTop: atTop, action: action))
    }
}
