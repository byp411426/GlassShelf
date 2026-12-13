import SwiftUI

struct CollectionEditorView: View {
    let request: CollectionEditor
    @ObservedObject var browser: ShelfBrowser
    @State private var name: String
    @State private var includeSelection: Bool
    @State private var error: String?
    @FocusState private var focused: Bool

    init(request: CollectionEditor, browser: ShelfBrowser) {
        self.request = request
        self.browser = browser
        _name = State(initialValue: request.name)
        _includeSelection = State(initialValue: !request.items.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(request.renaming == nil ? "新建分类" : "重命名分类", systemImage: "folder")
                .font(.headline)
            TextField("分类名称", text: $name)
                .textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit(save)
                .onChange(of: name) { _, _ in error = nil }
            if !request.items.isEmpty {
                Toggle("移入所选的 \(request.items.count) 项", isOn: $includeSelection)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { browser.editor = nil }.keyboardShortcut(.cancelAction)
                Button(request.renaming == nil ? "创建" : "保存", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16).frame(width: 268)
        .onAppear { focused = true }
    }

    private func save() {
        guard browser.editor?.id == request.id else { return }
        do {
            if let id = request.renaming {
                try browser.renameCollection(id, to: name)
            } else {
                _ = try browser.createCollection(named: name, moving: includeSelection ? request.items : [])
            }
            browser.editor = nil
        } catch {
            self.error = error.localizedDescription
            focused = true
        }
    }
}
