import SwiftUI
import Combine

/// 写评论 / 回复评论
struct ComposeView: View {
    let linkId: String
    var rootId: String = ""
    var replyId: String = ""
    var hint: String = "写评论"

    @State private var text = ""
    @State private var sending = false
    @State private var message: String?
    @ObservedObject private var auth = AuthStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if !auth.isLoggedIn {
                    Text("请先到设置页登录后再评论").font(.footnote).foregroundStyle(.orange)
                }
                TextField(hint, text: $text)

                Button(sending ? "发送中…" : "发送") { Task { await send() } }
                    .disabled(sending || text.trimmed.isEmpty || text.count > 1000 || !auth.isLoggedIn)

                if text.count > 1000 {
                    Text("评论太长（\(text.count)/1000）").font(.caption2).foregroundStyle(.orange)
                }

                if let message {
                    Text(message).font(.caption2).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(hint)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func send() async {
        sending = true
        defer { sending = false }
        do {
            try await WeyboxAPI.shared.createComment(linkId: linkId, text: text.trimmed,
                                                     rootId: rootId, replyId: replyId)
            dismiss()
        } catch {
            message = ErrorText.show(error, "发送评论")
        }
    }
}
