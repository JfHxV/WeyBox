import SwiftUI
import UIKit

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
    @State private var shareImage: UIImage?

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
        .task { await prepareShareImage() }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button { dismiss() } label: { Image(systemName: "xmark") }
            }
            ToolbarItem(placement: .confirmationAction) {
                if let shareImage {
                    ShareLink(item: Image(uiImage: shareImage),
                              preview: SharePreview("图片", image: Image(uiImage: shareImage))) {
                        Image(systemName: "square.and.arrow.down")
                    }
                    .accessibilityLabel("保存图片")
                }
            }
        }
    }

    /// watchOS 没有 Photos 框架，保存图片通过系统分享面板（“存储图像”）完成
    private func prepareShareImage() async {
        if ReviewDemoStore.shared.isLocalCommentImage(url) {
            shareImage = UIImage(contentsOfFile: url.path)
        } else {
            let result = await ImageLoader.shared.load(url, maxPixels: nil, animated: false, category: .postImage)
            shareImage = result.0
        }
    }
}
