import SwiftUI

/// 第三页：我的消息（回复我的 / 赞与收藏 / 综合）
struct MessagesView: View {
    @ObservedObject private var auth = AuthStore.shared

    var body: some View {
        if auth.isLoggedIn {
            MessagesList()
        } else {
            List {
                Text("登录后可以查看回复、点赞和收藏消息").font(.footnote).foregroundStyle(.secondary)
                NavigationLink("登录小黑盒") { LoginView() }
            }
            .navigationTitle("我的消息")
        }
    }
}

private struct MessagesList: View {
    @StateObject private var vm = PagedViewModel<HeyMessage>(what: "消息") { offset in
        let r = try await WeyboxAPI.shared.fetchMessages(listType: 2, offset: offset)
        return (r.items, r.rawCount)
    }

    var body: some View {
        PagedList(vm: vm, emptyText: "还没有消息", header: {
            NavigationLink {
                MessageListScreen(listType: 0, title: "回复我的")
            } label: {
                Label("回复我的", systemImage: "arrowshape.turn.up.left")
            }
            NavigationLink {
                MessageListScreen(listType: 1, title: "赞与收藏")
            } label: {
                Label("赞与收藏", systemImage: "heart")
            }
        }, row: { message in
            MessageRow(message: message)
        })
        .navigationTitle("我的消息")
    }
}

struct MessageListScreen: View {
    let listType: Int
    let title: String
    @StateObject private var vm: PagedViewModel<HeyMessage>

    init(listType: Int, title: String) {
        self.listType = listType
        self.title = title
        _vm = StateObject(wrappedValue: PagedViewModel<HeyMessage>(what: title) { offset in
            let r = try await WeyboxAPI.shared.fetchMessages(listType: listType, offset: offset)
            return (r.items, r.rawCount)
        })
    }

    var body: some View {
        PagedList(vm: vm, emptyText: "这里还没有消息") { message in
            MessageRow(message: message)
        }
        .navigationTitle(title)
    }
}

struct MessageRow: View {
    let message: HeyMessage
    @AppStorage("noImages") private var noImages = false

    var body: some View {
        if let linkId = message.linkId {
            NavigationLink(value: HeyPost(linkId: linkId,
                                          title: message.postTitle.isEmpty ? "帖子" : message.postTitle,
                                          author: message.userName, avatar: message.avatar,
                                          summary: "", images: [], isArticle: false)) {
                content
            }
        } else {
            content
        }
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 6) {
            if !noImages {
                RemoteImage(url: message.avatar, fill: true, maxPixels: 100, category: .avatar)
                    .frame(width: 20, height: 20)
                    .clipShape(Circle())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(message.userName).font(.caption.bold()).lineLimit(1)
                if !message.text.isEmpty { RichText(message.text).font(.caption2).lineLimit(3) }
                if !message.time.isEmpty { Text(message.time).font(.system(size: 10)).foregroundStyle(.secondary) }
            }
        }
    }
}
