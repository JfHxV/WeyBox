import SwiftUI
import Combine
import PhotosUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

/// 写评论 / 回复评论，可附带一张压缩后的图片。
struct ComposeView: View {
    let linkId: String
    var rootId: String = ""
    var replyId: String = ""
    var hint: String = "写评论"

    @State private var text = ""
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var imageData: Data?
    @State private var imagePreview: UIImage?
    @State private var sending = false
    @State private var message: String?
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var demo = ReviewDemoStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if !auth.isLoggedIn {
                    Text(demo.isEnabled ? "审核演示：评论只保存在本机" : "请先登录后再评论")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                TextField(hint, text: $text)

                if rootId.isEmpty {
                    HStack(spacing: 8) {
                        PhotosPicker(selection: $selectedPhoto, matching: .images) {
                            Label(imageData == nil ? "添加图片" : "更换图片", systemImage: "photo")
                                .font(.caption2)
                        }
                        if let preview = imagePreview {
                            Image(uiImage: preview)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 34, height: 34)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                            Button("移除") {
                                selectedPhoto = nil
                                imageData = nil
                                imagePreview = nil
                            }
                            .font(.caption2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onChange(of: selectedPhoto) { _, item in
                        guard let item else { return }
                        Task { await loadPhoto(item) }
                    }
                }

                Button(sending ? "发送中…" : "发送") { Task { await send() } }
                    .disabled(sending || (!auth.isLoggedIn && !demo.isEnabled) || (text.trimmed.isEmpty && imageData == nil) || text.count > 1000)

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

    @MainActor
    private func loadPhoto(_ item: PhotosPickerItem) async {
        do {
            guard let original = try await item.loadTransferable(type: Data.self),
                  let compressed = compressPhoto(original),
                  let preview = UIImage(data: compressed) else {
                message = "无法读取这张图片，请重新选择"
                return
            }
            imageData = compressed
            imagePreview = preview
            message = nil
        } catch {
            message = "读取图片失败，请重试"
        }
    }

    private func compressPhoto(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else { return nil }
        var quality: CGFloat = 0.82
        while quality >= 0.34 {
            let output = NSMutableData()
            if let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(destination, thumbnail,
                                          [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                if CGImageDestinationFinalize(destination), output.length <= 4_500_000 { return output as Data }
            }
            quality -= 0.12
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, thumbnail,
                                  [kCGImageDestinationLossyCompressionQuality: 0.3] as CFDictionary)
        return CGImageDestinationFinalize(destination) && output.length <= 5_000_000 ? output as Data : nil
    }

    private func send() async {
        sending = true
        defer { sending = false }
        if demo.isEnabled {
            demo.addComment(postID: linkId, rootID: rootId, replyID: replyId,
                            text: text.trimmed, imageData: imageData)
            dismiss()
            return
        }
        do {
            try await WeyboxAPI.shared.createComment(linkId: linkId, text: text.trimmed,
                                                     rootId: rootId, replyId: replyId,
                                                     imageData: imageData)
            dismiss()
        } catch {
            message = ErrorText.show(error, "发送评论")
        }
    }
}
