import SwiftUI
import Combine

@MainActor
final class LoginViewModel: ObservableObject {
    @Published var qr: QRCode?
    @Published var status = "正在获取二维码…"
    @Published var scanned = false
    @Published var isError = false

    var onSuccess: () -> Void = {}
    private var task: Task<Void, Never>?

    func start() {
        task?.cancel()
        task = Task { await run() }
    }

    func stopQR() { task?.cancel() }

    func stop() { stopQR() }

    private func run() async {
        qr = nil
        scanned = false
        isError = false
        status = "正在获取二维码…"
        do {
            let login = try await WeyboxAPI.shared.fetchQRLogin()
            guard let code = QRCode(text: login.url) else {
                status = "二维码生成失败"
                isError = true
                return
            }
            qr = code
            status = "请用小黑盒 App 扫码"

            var failures = 0
            while !Task.isCancelled {
                do {
                    switch try await WeyboxAPI.shared.checkQR(key: login.key) {
                    case .success(let cookie):
                        if AuthStore.shared.save(cookie: cookie) {
                            onSuccess()
                        } else {
                            qr = nil
                            isError = true
                            status = "无法安全保存登录信息，请重新获取二维码"
                        }
                        return
                    case .scanned:
                        scanned = true
                        status = "已扫码，请在手机确认"
                    case .waiting:
                        break
                    }
                    failures = 0
                } catch {
                    if Task.isCancelled { return }
                    failures += 1
                    if failures >= 5 { throw error }
                }
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
        } catch {
            if Task.isCancelled || error is CancellationError { return }
            qr = nil
            isError = true
            status = ErrorText.show(error, "获取登录二维码")
        }
    }
}

struct QRCodeView: View {
    let qr: QRCode

    var body: some View {
        Canvas { ctx, size in
            let quiet = 2
            let n = qr.size + quiet * 2
            let cell = min(size.width, size.height) / CGFloat(n)
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            for y in 0..<qr.size {
                for x in 0..<qr.size where qr.modules[y][x] {
                    let rect = CGRect(x: CGFloat(x + quiet) * cell, y: CGFloat(y + quiet) * cell, width: cell, height: cell)
                    ctx.fill(Path(rect), with: .color(.black))
                }
            }
        }
    }
}

struct LoginView: View {
    @StateObject private var vm = LoginViewModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if let qr = vm.qr {
                    QRCodeView(qr: qr)
                        .frame(width: 130, height: 130)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay {
                            if vm.scanned {
                                ZStack {
                                    Color.black.opacity(0.6)
                                    ProgressView()
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                        }
                } else if vm.isError {
                    Image(systemName: "exclamationmark.triangle").font(.title2).foregroundStyle(.orange)
                } else {
                    ProgressView().padding(.vertical, 30)
                }

                Text(vm.status)
                    .font(.caption2)
                    .multilineTextAlignment(.center)

                if vm.isError {
                    Button("重新获取") { vm.start() }
                }
            }
        }
        .navigationTitle("登录")
        .onAppear {
            vm.onSuccess = { dismiss() }
            vm.start()
        }
        .onDisappear { vm.stop() }
    }
}
