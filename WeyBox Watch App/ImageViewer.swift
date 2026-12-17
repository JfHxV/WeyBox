import SwiftUI
import UIKit
import Photos

struct ImageItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct OpenImageKey: EnvironmentKey {
    static let defaultValue: (URL) -> Void = { _ in }
}

extension EnvironmentValues {
    /// 任何视图里调用 openImage(url)，都会在根视图弹出全屏看图
    var openImage: (URL) -> Void {
        get { self[OpenImageKey.self] }
        set { self[OpenImageKey.self] = newValue }
    }
}

/// 全屏看图：点按在 1x / 2.5x 之间切换，表冠缩放，放大后拖动平移；GIF 会播放
struct ImageViewer: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var zoom = 1.0
    @State private var offset = CGSize.zero
    @State private var dragBase = CGSize.zero
    @State private var saveMessage: String?
    @State private var saving = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Group {
                if ReviewDemoStore.shared.isLocalCommentImage(url),
                   let image = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    RemoteImage(url: url, fill: false, maxPixels: nil, animated: true, category: .postImage)
                }
            }
            .scaleEffect(zoom)
            .offset(offset)
            .gesture(
                DragGesture()
                    .onChanged { v in
                        guard zoom > 1 else { return }
                        offset = CGSize(width: dragBase.width + v.translation.width,
                                        height: dragBase.height + v.translation.height)
                    }
                    .onEnded { _ in dragBase = offset }
            )
            .onTapGesture {
                withAnimation { zoom = zoom > 1 ? 1 : 2.5 }
            }
        }
        .focusable()
        .digitalCrownRotation($zoom, from: 1, through: 5, by: 0.1, sensitivity: .medium,
                              isContinuous: false, isHapticFeedbackEnabled: true)
        .onChange(of: zoom) { value in
            if value <= 1 {
                offset = .zero
                dragBase = .zero
            }
        }
        .overlay(alignment: .bottom) {
            if let saveMessage {
                Text(saveMessage).font(.system(size: 10)).padding(4)
                    .background(.black.opacity(0.7), in: Capsule())
                    .padding(.bottom, 4)
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button { dismiss() } label: { Image(systemName: "xmark") }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button { Task { await save() } } label: { Image(systemName: "square.and.arrow.down") }
                    .disabled(saving)
                    .accessibilityLabel("保存图片")
            }
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        var image: UIImage?
        if ReviewDemoStore.shared.isLocalCommentImage(url) {
            image = UIImage(contentsOfFile: url.path)
        } else {
            let result = await ImageLoader.shared.load(url, maxPixels: nil, animated: false, category: .postImage)
            image = result.0
        }
        guard let image else { return flash("保存出错") }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return flash("没有相册权限") }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
            flash("已保存到相册")
        } catch {
            flash(ErrorText.isDebug ? error.localizedDescription : "保存出错")
        }
    }

    private func flash(_ text: String) {
        saveMessage = text
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            saveMessage = nil
        }
    }
}
