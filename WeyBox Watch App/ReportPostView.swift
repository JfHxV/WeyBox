import SwiftUI

/// 原因列表和举报提交均使用小黑盒官网接口。
struct ReportPostView: View {
    let linkId: String
    let title: String
    var commentId: String? = nil

    private var targetID: String { commentId ?? linkId }
    private var targetName: String { commentId == nil ? "帖子" : "评论" }

    @State private var reasons: [String] = []
    @State private var selectedReason = ""
    @State private var explanation = ""
    @State private var loading = false
    @State private var submitting = false
    @State private var submitted = false
    @State private var confirmSubmission = false
    @State private var error: String?
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var demo = ReviewDemoStore.shared

    private var canReport: Bool { auth.isLoggedIn && !demo.isEnabled }
    private var reasonsRequestID: String {
        "\(linkId)|\(auth.userId)|\(canReport)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                RichText(title).font(.footnote).lineLimit(3)

                if demo.isEnabled {
                    demoForm
                } else if !auth.isReady {
                    ProgressView()
                } else if !auth.isLoggedIn {
                    Text("请先登录小黑盒账号后举报。")
                        .font(.caption2).foregroundStyle(.secondary)
                    NavigationLink("去登录") { LoginView() }
                } else if submitted {
                    Label("举报已提交小黑盒", systemImage: "checkmark.circle")
                        .font(.footnote).foregroundStyle(.green)
                    Text("由小黑盒审核处理。")
                        .font(.caption2).foregroundStyle(.secondary)
                } else {
                    reportForm
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("举报\(targetName)")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: reasonsRequestID) {
            confirmSubmission = false
            reasons = []
            selectedReason = ""
            error = nil
            if canReport && !submitted { await loadReasons() }
        }
        .alert("提交举报？", isPresented: $confirmSubmission) {
            Button("取消", role: .cancel) { }
            Button("提交举报", role: .destructive) { Task { await submit() } }
        } message: {
            Text("将以当前账号向小黑盒举报此\(targetName)。原因：\(HTMLText.plain(selectedReason))")
        }
    }

    @ViewBuilder
    private var reportForm: some View {
        if loading {
            ProgressView("获取举报原因…")
        } else if reasons.isEmpty {
            Button("重新获取举报原因") { Task { await loadReasons() } }
        } else {
            Text("请选择举报原因").font(.caption.bold())
            Text("以下选项由小黑盒根据当前帖子返回。")
                .font(.caption2).foregroundStyle(.secondary)
            ForEach(reasons, id: \.self) { reason in
                Button {
                    selectedReason = reason
                } label: {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: selectedReason == reason ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selectedReason == reason ? Color.orange : Color.secondary)
                        RichText(displayReason(reason))
                            .font(.caption2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.vertical, 3)
                .disabled(submitting)
                .accessibilityAddTraits(selectedReason == reason ? [.isSelected] : [])
            }

            Button("刷新举报原因") { Task { await loadReasons() } }
                .font(.caption2)
                .disabled(submitting)

            TextField("补充说明（选填）", text: $explanation)
                .disabled(submitting)
                .onChange(of: explanation) { _, value in
                    if value.count > 500 { explanation = String(value.prefix(500)) }
                }
            Text("\(explanation.count)/500 字，请如实填写举报信息。")
                .font(.caption2).foregroundStyle(.secondary)

            Button(role: .destructive) { confirmSubmission = true } label: {
                if submitting {
                    ProgressView("提交中…")
                } else {
                    Label("提交举报", systemImage: "flag")
                }
            }
            .disabled(submitting || selectedReason.isEmpty)
        }

        if let error {
            Text(error).font(.caption2).foregroundStyle(.red)
        }
    }

    private func loadReasons() async {
        guard canReport, !loading else { return }
        loading = true
        error = nil
        // 原因与帖子绑定，不缓存或回退到通用列表；“情投一盒”等分区的专属原因也原样保留。
        let requestedPostID = linkId
        let requestedUserID = auth.userId
        reasons = []
        selectedReason = ""
        defer { loading = false }
        do {
            let values = try await WeyboxAPI.shared.fetchPostReportReasons(linkId: requestedPostID, commentId: commentId)
            try Task.checkCancellation()
            guard canReport, linkId == requestedPostID, auth.userId == requestedUserID else { return }
            reasons = values
        } catch {
            if Task.isCancelled || error is CancellationError { return }
            self.error = ErrorText.show(error, "获取举报原因")
        }
    }

    /// 官网原因可能含表情 img 标签；先保留 alt 中的表情编码，再移除样式标签。
    private func displayReason(_ value: String) -> String {
        let withEmoji = value.replacingOccurrences(
            of: "<img\\b[^>]*\\balt\\s*=\\s*[\"']([^\"']*)[\"'][^>]*>",
            with: "$1", options: [.regularExpression, .caseInsensitive])
        return HTMLText.plain(withEmoji)
    }

    private func submit() async {
        guard canReport, !submitting, !submitted, reasons.contains(selectedReason) else { return }
        submitting = true
        error = nil
        defer { submitting = false }
        do {
            let note = explanation.trimmingCharacters(in: .whitespacesAndNewlines)
            if let commentId {
                try await WeyboxAPI.shared.reportComment(linkId: linkId, commentId: commentId,
                                                         reason: selectedReason, description: note)
            } else {
                try await WeyboxAPI.shared.reportPost(linkId: linkId, reason: selectedReason, description: note)
            }
            submitted = true
        } catch {
            // 保留输入，展示服务器拒绝、登录或安全验证原因，允许用户手动重试。
            self.error = ErrorText.show(error, "举报")
        }
    }

    @ViewBuilder
    private var demoForm: some View {
        if demo.isReported(targetID) {
            Label("已提交（演示，仅保存在本机）", systemImage: "checkmark.circle")
                .font(.footnote).foregroundStyle(.green)
        } else {
            Text("演示模式：举报只保存在本机，不会发送给小黑盒。")
                .font(.caption2).foregroundStyle(.orange)
            ForEach(ReviewDemoStore.reportReasons, id: \.self) { reason in
                Button { selectedReason = reason } label: {
                    HStack(spacing: 6) {
                        Image(systemName: selectedReason == reason ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selectedReason == reason ? Color.orange : Color.secondary)
                        Text(reason).font(.caption2)
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(.plain)
            }
            Button(role: .destructive) {
                demo.submitReport(targetID: targetID)
            } label: { Label("提交举报", systemImage: "flag") }
            .disabled(selectedReason.isEmpty)
        }
    }
}
