import AppKit
import Combine

enum ShelfPlace: Hashable {
    case home, infrequent, folder(URL), collection(UUID)
    var folder: URL? { if case let .folder(url) = self { return url }; return nil }
    var collectionID: UUID? { if case let .collection(id) = self { return id }; return nil }

    func title(in store: ShelfStore) -> String {
        switch self {
        case .home: return "暂存架"
        case .infrequent: return "不常用"
        case .folder(let url): return url.lastPathComponent
        case .collection(let id): return store.collection(id)?.name ?? "分类"
        }
    }
}

struct CollectionEditor: Identifiable {
    let id = UUID()
    var renaming: UUID?
    var items: [URL] = []
    var name = ""
}

@MainActor
final class ShelfBrowser: ObservableObject {
    let store: ShelfStore
    @Published private(set) var path: [ShelfPlace] = [.home]
    @Published private(set) var children: [URL] = []
    private(set) var folderNames = Set<String>()
    @Published private(set) var selection: Set<URL> = []
    @Published var returnTo: URL?
    @Published var busy: String?
    @Published var editor: CollectionEditor?
    @Published private var previousGrouping: [ShelfCollection]?
    private var groupingAfterEdit: [ShelfCollection]?
    var canUndoGrouping: Bool { previousGrouping != nil && groupingAfterEdit == store.collections }
    private var savedSelection: [ShelfPlace: Set<URL>] = [:]
    private var anchor: URL?
    private var listing: Task<Void, Never>?
    private var copyCount = 0
    var current: ShelfPlace { path.last ?? .home }
    init(store: ShelfStore) { self.store = store }

    func requestRename(_ id: UUID) {
        guard let item = store.collection(id) else { return }
        editor = CollectionEditor(renaming: id, name: item.name)
    }

    func enterCollection(_ id: UUID) {
        guard store.collection(id) != nil else { return }
        if current != .home { go(.home) }
        go(.collection(id))
    }

    func createCollection(named name: String, moving urls: [URL]) throws -> UUID {
        let before = store.collections
        let id = try store.createCollection(named: name, moving: urls)
        allowUndo(before)
        resetSelection()
        enterCollection(id)
        return id
    }

    func renameCollection(_ id: UUID, to name: String) throws {
        let before = store.collections
        try store.renameCollection(id, to: name)
        allowUndo(before)
    }

    private func resetSelection() {
        selection.removeAll()
        savedSelection.removeAll()
        anchor = nil
    }

    func dissolveCollection(_ id: UUID) {
        guard store.collection(id) != nil else { return }
        let before = store.collections
        do {
            try store.saveCollections(before.filter { $0.id != id })
            if path.contains(.collection(id)) { go(.home) }
            resetSelection()
            allowUndo(before)
        } catch { store.error = error.localizedDescription }
    }

    private func allowUndo(_ before: [ShelfCollection]) {
        previousGrouping = before
        groupingAfterEdit = store.collections
    }

    func undoGrouping() {
        guard canUndoGrouping, let previousGrouping else { return }
        do {
            try store.saveCollections(previousGrouping)
            self.previousGrouping = nil
            groupingAfterEdit = nil
            if let id = current.collectionID, store.collection(id) == nil { go(.home) }
            resetSelection()
        } catch { store.error = error.localizedDescription }
    }

    @discardableResult func move(_ urls: [URL], to collectionID: UUID?) -> Bool {
        guard !urls.isEmpty else { return false }
        let before = store.collections
        do {
            try store.move(urls, to: collectionID)
            resetSelection()
            allowUndo(before)
            return true
        } catch {
            store.error = error.localizedDescription
            return false
        }
    }

    @discardableResult func importToCollection(_ board: NSPasteboard, id: UUID) -> Bool {
        receive(board, at: .collection(id))
    }

    @discardableResult func receive(_ board: NSPasteboard, at place: ShelfPlace) -> Bool {
        store.receive(board, importWith: { self.add($0, at: place) })
    }

    @discardableResult func add(_ urls: [URL], at place: ShelfPlace) -> Bool {
        if let id = place.collectionID {
            let ok = store.add(urls, collectionID: id)
            if ok {
                resetSelection()
                previousGrouping = nil
            }
            return ok
        }
        return add(urls, to: place.folder)
    }

    func go(_ place: ShelfPlace) {
        guard place != current else { return }
        savedSelection[current] = selection
        if let index = path.firstIndex(of: place) {
            let old = path[index + 1]
            path = Array(path.prefix(index + 1))
            returnTo = old.folder
        } else { path.append(place); returnTo = nil }
        selection = savedSelection[place] ?? []
        anchor = nil
        children = []
        refresh()
    }

    func refresh() {
        listing?.cancel()
        guard let dir = current.folder else { return }
        listing = Task {
            do {
                let (urls, names) = try await Task.detached(priority: .userInitiated) {
                    let urls = try ShelfDirectory.children(of: dir)
                    return (urls, Set(urls.filter(ShelfDirectory.isFolder).map(\.lastPathComponent)))
                }.value
                guard !Task.isCancelled, current.folder == dir else { return }
                folderNames = names
                children = urls
                selection.formIntersection(urls)
            } catch { if !Task.isCancelled { store.error = error.localizedDescription } }
        }
    }

    func open(_ file: ShelfFile) {
        let url = file.location
        if ShelfDirectory.isFolder(url) {
            guard FileManager.default.isReadableFile(atPath: url.path) else { store.error = "没有读取此文件夹的权限。"; return }
            go(.folder(url))
        } else if !NSWorkspace.shared.open(url) {
            store.error = "无法打开 \(url.lastPathComponent)"; return
        }
        store.recordActivity([url], opened: url)
    }

    func select(_ url: URL, flags: NSEvent.ModifierFlags, visible: [URL]) {
        selection.formIntersection(visible)
        if flags.contains(.shift), let anchor, let start = visible.firstIndex(of: anchor), let end = visible.firstIndex(of: url) {
            let range = visible[min(start,end)...max(start,end)]
            if flags.contains(.command) { selection.formUnion(range) } else { selection = Set(range) }
        } else if flags.contains(.command) {
            if !selection.insert(url).inserted { selection.remove(url) }
            anchor = url
        } else {
            selection = [url]; anchor = url
        }
    }

    func group(for url: URL, visible: [URL]) -> [URL] {
        if !selection.contains(url) { select(url, flags: [], visible: visible) }
        return visible.filter(selection.contains)
    }

    func selectAll(_ visible: [URL]) { selection = Set(visible) }

    @discardableResult func add(_ urls: [URL], to folder: URL?) -> Bool {
        guard !urls.isEmpty else { return false }
        guard let folder else {
            let ok = store.add(urls)
            if ok {
                previousGrouping = nil
                if current != .home { go(.home) }
                resetSelection()
                if let receipt = store.lastImport,
                   let destination = store.collections.first(where: { $0.memberIDs.contains(receipt.fileID) }),
                   store.files.filter({ $0.addedAt == receipt.time }).allSatisfy({ destination.memberIDs.contains($0.id) }) {
                    enterCollection(destination.id)
                }
            }
            return ok
        }
        copyCount += 1
        busy = "正在复制到 \(folder.lastPathComponent)…"
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try ShelfDirectory.copy(urls, into: folder) }.value
                store.recordActivity([folder])
            } catch { store.error = error.localizedDescription }
            copyCount -= 1
            if copyCount == 0 { busy = nil }
            if current.folder == folder { refresh() }
        }
        return true
    }

    @discardableResult func receive(_ board: NSPasteboard, into folder: URL?) -> Bool {
        store.receive(board, importWith: { self.add($0, to: folder) })
    }

    func copy(_ urls: [URL], paths: Bool) {
        guard !urls.isEmpty else { return }
        if paths {
            let pb = NSPasteboard.general
            pb.clearContents()
            if pb.setString(urls.map(\.path).joined(separator: "\n"), forType: .string) { store.recordActivity(urls) }
        } else {
            Task {
                do {
                    let files = try await Task.detached { try ShelfDirectory.attachments(for: urls) }.value
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    if pb.writeObjects(files.map { $0 as NSURL }) { store.recordActivity(urls + files) }
                } catch { store.error = error.localizedDescription }
            }
        }
    }
}
