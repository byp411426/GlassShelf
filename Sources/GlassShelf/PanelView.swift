import SwiftUI

extension Notification.Name {
    static let shelfSelectAll = Self("GlassShelf.selectAll")
    static let shelfNewCollection = Self("GlassShelf.newCollection")
    static let shelfCopy = Self("GlassShelf.copy")
}

struct ShelfView: View {
    @ObservedObject var store: ShelfStore
    @ObservedObject var browser: ShelfBrowser
    @ObservedObject var settings: ShelfSettings
    @State private var settingsOpen = false
    let choose: () -> Void
    let hide: () -> Void
    @AppStorage("shelf.period") private var period = ShelfPeriod.all
    @AppStorage("shelf.order") private var order = ShelfOrder.smart
    @State private var query = ""
    @FocusState private var searchFocus: Bool
    @Environment(\.accessibilityReduceTransparency) var solid
    @Environment(\.accessibilityReduceMotion) var reduced

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { tick in
            let date = tick.date
            let inactive = store.unfiled.filter { store.isInfrequent($0, at: date) }
            let rows = entries(at: date)
            let groups = visibleCollections
            let urls = rows.map(\.location)
            let selected = urls.filter(browser.selection.contains)
            VStack(spacing: 0) {
                HStack(spacing: 9) {
                    if browser.path.count > 1 {
                        tool("chevron.left", "返回上一级") { browser.go(browser.path[browser.path.count - 2]) }
                    }
                    HStack(spacing: 7) {
                        Image(systemName: browser.current == .home ? "square.grid.2x2" : "folder")
                        Text(browser.current.title(in: store)).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                        Text("\(rows.count + groups.count)").monospacedDigit().font(.callout).foregroundStyle(.secondary)
                        Spacer()
                    }.overlay(WindowGrip().accessibilityHidden(true))
                    Button { browser.receive(.general, at: browser.current) } label: {
                        Label("粘贴", systemImage: "clipboard")
                    }.help("粘贴截图、文件或路径（⌘V）")
                    if browser.current.folder == nil {
                        tool("folder.badge.plus", "新建分类（⇧⌘N）") {
                            browser.editor = CollectionEditor(items: selected)
                        }
                        .popover(item: $browser.editor) { request in
                            CollectionEditorView(request: request, browser: browser)
                        }
                    }
                    tool("plus", "添加文件", choose)
                    tool("gearshape", "设置") { settingsOpen.toggle() }
                        .popover(isPresented: $settingsOpen) { ShelfSettingsView(settings: settings) }
                    tool("minus", "收起暂存架（Esc）", hide)
                }.buttonStyle(.borderless).padding(.horizontal, 16).padding(.vertical, 11)
                Divider()
                HStack(spacing: 10) {
                    if browser.current == .home {
                        Picker("时间范围", selection: $period) {
                            ForEach(ShelfPeriod.allCases, id: \.self) { Text($0.label).tag($0) }
                        }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    } else {
                        Menu {
                            ForEach(browser.path.dropLast(), id: \.self) { place in
                                Button(place.title(in: store)) { browser.go(place) }
                            }
                        } label: { Label("上级目录", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                        .menuStyle(.borderlessButton).fixedSize()
                    }
                    Spacer()
                    Menu {
                        Picker("排序", selection: $order) {
                            ForEach(ShelfOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    } label: { Label(order.rawValue, systemImage: "arrow.up.arrow.down") }
                    .menuStyle(.borderlessButton).fixedSize()
                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜索", text: $query).focused($searchFocus).textFieldStyle(.plain)
                        if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain) }
                    }.frame(width: 98).padding(.horizontal, 7).padding(.vertical, 4)
                        .background(.primary.opacity(0.06), in: Capsule())
                }.font(.system(size: 11)).padding(.horizontal, 16).padding(.vertical, 8)

                if rows.isEmpty && groups.isEmpty {
                    VStack(spacing: 9) {
                        EmptyFolder(lifted: store.receiving).accessibilityHidden(true)
                        Text(emptyTitle).font(.callout).foregroundStyle(.secondary)
                        if !query.isEmpty || (browser.current == .home && period != .all) {
                            Button("查看全部") { query = ""; period = .all }
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 126), spacing: 8)], spacing: 8) {
                                ForEach(groups) { group in
                                    CollectionCard(collection: group, store: store, browser: browser)
                                }
                                ForEach(rows, id: \.location) { file in
                                    FileCard(file: file, count: file.stats(in: browser.current == .home ? period : .all, at: date).count,
                                             visible: urls, browser: browser)
                                        .id(file.location)
                                }
                            }.padding(.horizontal, 14).padding(.vertical, 5)
                        }
                        .onChange(of: store.lastImport) { _, receipt in
                            if let receipt, let file = store.files.first(where: { $0.id == receipt.fileID }) {
                                proxy.scrollTo(file.location, anchor: .center)
                            }
                        }
                        .onAppear { if let url = browser.returnTo { proxy.scrollTo(url, anchor: .center) } }
                        .onChange(of: browser.returnTo) { _, url in if let url { proxy.scrollTo(url, anchor: .center) } }
                    }.id(browser.current)
                }
                if let error = store.error {
                    HStack { Image(systemName: "exclamationmark.circle"); Text(error).lineLimit(3); Spacer()
                        tool("xmark", "关闭提示") { store.error = nil }
                    }.font(.caption).padding(.horizontal, 14)
                }
                Divider().padding(.top, 5)
                HStack(spacing: 8) {
                    Button {
                        browser.go(browser.current == .infrequent ? .home : .infrequent)
                    } label: {
                        Label("不常用 \(inactive.count)", systemImage: "archivebox")
                    }.buttonStyle(.borderless).help("30 天没有使用的暂存项目")
                    if let busy = browser.busy { ProgressView().controlSize(.mini); Text(busy).lineLimit(1) }
                    else { organizationActions(selected: selected, rows: rows) }
                    Spacer()
                    Text("\(ShelfSettings.shortcutLabel) 显隐").help("Command + Option + T")
                    Text("·"); Text("Esc 收起")
                }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 8)
            }
            .onReceive(NotificationCenter.default.publisher(for: .shelfNewCollection)) { _ in
                if browser.current.folder == nil && browser.editor == nil {
                    browser.editor = CollectionEditor(items: selected)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .shelfSelectAll)) { _ in browser.selectAll(urls) }
            .onReceive(NotificationCenter.default.publisher(for: .shelfCopy)) { _ in browser.copy(selected, paths: false) }
        }
        .background {
            if solid { Color(nsColor: .windowBackgroundColor) }
            else {
                LinearGradient(colors: [.white.opacity(0.11), .clear, .cyan.opacity(0.045)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 21, style: .continuous)
                .strokeBorder(store.receiving ? AnyShapeStyle(Color.accentColor) :
                    AnyShapeStyle(LinearGradient(colors: [.white.opacity(0.82), .white.opacity(0.08), .white.opacity(0.43)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing)), lineWidth: store.receiving ? 2 : 1)
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
        .animation(reduced ? nil : .easeOut(duration: 0.15), value: store.receiving)
        .onChange(of: store.collections) { _, _ in
            if !query.isEmpty && browser.current == .home { query = "" }
        }
        .onChange(of: browser.current) { _, _ in query = ""; searchFocus = false }
        .onChange(of: store.lastImport) { _, receipt in
            if let receipt, let file = store.files.first(where: { $0.id == receipt.fileID }),
               !query.isEmpty && !file.location.path.localizedCaseInsensitiveContains(query) { query = "" }
        }
    }

    private var visibleCollections: [ShelfCollection] {
        guard browser.current == .home else { return [] }
        if query.isEmpty { return store.collections }
        return store.collections.filter { collection in
            collection.name.localizedCaseInsensitiveContains(query) ||
            store.members(of: collection.id).contains { $0.location.path.localizedCaseInsensitiveContains(query) }
        }
    }

    @ViewBuilder
    private func organizationActions(selected: [URL], rows: [ShelfFile]) -> some View {
        if !selected.isEmpty {
            Text("已选 \(selected.count) 项").monospacedDigit().fixedSize()
            if browser.current.folder == nil {
                Menu {
                    Button("新建分类…") { browser.editor = CollectionEditor(items: selected) }
                    if browser.current.collectionID != nil {
                        Button("暂存架首页") { browser.move(selected, to: nil) }
                    }
                    ForEach(store.collections.filter { $0.id != browser.current.collectionID }) { group in
                        Button(group.name) { browser.move(selected, to: group.id) }
                    }
                } label: { Label("移到", systemImage: "folder") }
                .menuStyle(.borderlessButton).fixedSize()
            }
        } else if browser.canUndoGrouping, browser.current.folder == nil {
            Button("撤销整理", action: browser.undoGrouping).buttonStyle(.borderless)
        } else if browser.current == .home && query.isEmpty {
            let batch = store.recentBatch(in: rows)
            if !batch.isEmpty {
                Button("整理最近 \(batch.count) 项") { browser.editor = CollectionEditor(items: batch) }
                    .buttonStyle(.borderless).foregroundStyle(Color.accentColor)
                    .help("将最近一批导入的项目移到新分类")
            }
        }
    }

    private func entries(at now: Date) -> [ShelfFile] {
        let rows: [ShelfFile]
        if browser.current.folder != nil {
            let ordered = ShelfStore.sorted(store.entries(browser.children), in: .all, by: order, at: now)
            let directories = browser.folderNames
            rows = ordered.filter { directories.contains($0.location.lastPathComponent) } + ordered.filter { !directories.contains($0.location.lastPathComponent) }
        } else if let id = browser.current.collectionID {
            rows = ShelfStore.sorted(store.members(of: id), in: .all, by: order, at: now)
        } else {
            let scope = browser.current == .home ? period : .all
            rows = ShelfStore.sorted(store.unfiled, in: scope, by: order, at: now).filter {
                let cold = store.isInfrequent($0, at: now)
                return browser.current == .infrequent ? cold : !cold || !query.isEmpty
            }
        }
        return query.isEmpty ? rows : rows.filter { $0.location.path.localizedCaseInsensitiveContains(query) }
    }

    private var emptyTitle: String {
        if !query.isEmpty { return "没有匹配的文件" }
        switch browser.current {
        case .infrequent: return "没有 30 天未使用的项目"
        case .folder: return "此文件夹为空"
        case .collection: return "此分类为空"
        case .home: return store.files.isEmpty ? "拖入文件，或按 ⌘V 粘贴" : "当前范围没有文件"
        }
    }

    private func tool(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(width: 23, height: 23) }
            .buttonStyle(.borderless).help(label).accessibilityLabel(label)
    }
}
