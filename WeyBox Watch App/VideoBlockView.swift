import SwiftUI
import AVFoundation
import AVKit

/// 视频帖：封面 + “视频”标识，点击进入播放。没有播放地址时点击仍可全屏看封面。
struct VideoBlockView: View {
    let cover: URL
    let video: URL?
    @Environment(\.openImage) private var openImage

    var body: some View {
        Group {
            if let video {
                NavigationLink { VideoPlayerPage(url: video) } label: { coverView }
                    .buttonStyle(.plain)
            } else {
                coverView.onTapGesture { openImage(cover) }
            }
        }
    }

    private var coverView: some View {
        RemoteImage(url: cover, fill: false, maxPixels: 700)
            .frame(maxWidth: .infinity)
            .overlay {
                Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(.white)
            }
            .overlay(alignment: .topLeading) {
                Label("视频", systemImage: "video.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(4)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct VideoPlayerPage: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .onAppear {
                let p = AVPlayer(url: url)
                player = p
                p.play()
            }
            .onDisappear { player?.pause(); player = nil }
    }
}
