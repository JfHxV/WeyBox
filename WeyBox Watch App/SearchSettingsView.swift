import SwiftUI

struct SearchSettingsView: View {
    @ObservedObject private var history = SearchHistory.shared
    @State private var selected = Set<String>()

    var body: some View {
        List {
            Section("保留数量") {
                Picker("搜索记录", selection: Binding<Int>(
                    get: { history.limit },
                    set: { history.setLimit($0) }
                )) {
                    Text("2 条").tag(2)
                    Text("5 条").tag(5)
                    Text("10 条").tag(10)
                }
            }
            Section("搜索记录") {
                if history.items.isEmpty {
                    Text("暂无搜索记录").font(.caption2).foregroundStyle(.secondary)
                } else {
                    ForEach(history.items, id: \.self) { item in
                        Button {
                            if selected.contains(item) { selected.remove(item) }
                            else { selected.insert(item) }
                        } label: {
                            HStack {
                                Text(item).foregroundStyle(.primary)
                                Spacer()
                                if selected.contains(item) {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                    Button("清除选中记录", role: .destructive) {
                        for item in selected { history.remove(item) }
                        selected.removeAll()
                    }
                    .disabled(selected.isEmpty)
                    Button("一键清除全部记录", role: .destructive) {
                        history.clear()
                        selected.removeAll()
                    }
                }
            }
        }
        .navigationTitle("搜索")
    }
}
