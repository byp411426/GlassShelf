import AppKit
import Combine

enum ShelfPeriod: Int, CaseIterable {
    case all = 0, week = 7, month = 30
    var label: String { self == .all ? "全部" : "近\(rawValue)天" }
    func start(at now: Date) -> Date {
        self == .all ? .distantPast : now.addingTimeInterval(-Double(rawValue) * 86_400)
    }
}

enum ShelfOrder: String, CaseIterable {
    case smart = "综合排序", recent = "最近活动", frequent = "使用次数"
}

struct ShelfFile: Identifiable, Equatable, Codable {
    let id: UUID
    var location: URL
    var bookmark: Data?
    // Optional fields also read the original bookmark-only records.
    var addedAt: Date?
    var lastUsedAt: Date?
    var lastOpenedAt: Date?
    var totalUses: Int?
    var recentUses: [Date]?

    init(_ url: URL, at date: Date = Date(), bookmark shouldBookmark: Bool = true) {
        id = UUID()
        location = url.standardizedFileURL
        bookmark = shouldBookmark ? try? location.bookmarkData() : nil
        addedAt = date
    }

    mutating func refresh() {
        guard let bookmark else { return }
        var stale = false
        guard let resolved = try? URL(resolvingBookmarkData: bookmark,
                                      options: [.withoutUI, .withoutMounting],
                                      relativeTo: nil, bookmarkDataIsStale: &stale) else { return }
        location = resolved.standardizedFileURL
        if stale { self.bookmark = try? location.bookmarkData() }
    }

    var latest: Date { max(lastUsedAt ?? .distantPast, addedAt ?? .distantPast) }
    var available: Bool { FileManager.default.isReadableFile(atPath: location.path) }
    var pasteboardWriter: NSPasteboardWriting? { available ? location as NSURL : nil }

    func stats(in period: ShelfPeriod, at now: Date) -> (count: Int, score: Double) {
        let cutoff = max(period.start(at: now), ShelfPeriod.month.start(at: now))
        let events = (recentUses ?? []).filter { $0 >= cutoff }
        let halfLife = period == .week ? 3.5 : 10.0
        func weight(_ date: Date) -> Double {
            exp2(-max(0, now.timeIntervalSince(date)) / (halfLife * 86_400))
        }
        let score = events.reduce(0.0) { $0 + weight($1) } + 0.45 * weight(latest)
        return (period == .all ? totalUses ?? 0 : events.count, score)
    }
}

struct ShelfImport: Equatable {
    let fileID: UUID
    let time: Date
}

final class ShelfStore: ObservableObject {
    @Published private(set) var files: [ShelfFile] = []
    @Published private(set) var collections: [ShelfCollection] = []
    @Published var receiving = false
    @Published var error: String?
    @Published private(set) var lastImport: ShelfImport?
    private var childHistory: [String: ShelfFile] = [:]
    let trackingSince: Date
    private let preferences: UserDefaults
    private let captureDirectory: URL
    private let key = "fileBookmarks.v1"
    private let collectionKey = "shelf.collections.v1"
    private var collectionsReadable = true
    private var lastImage: (board: NSPasteboard.Name, change: Int, url: URL)?

    init(_ preferences: UserDefaults = .standard, captureDirectory: URL? = nil) {
        self.preferences = preferences
        trackingSince = preferences.object(forKey: "trackingSince") as? Date ?? Date()
        preferences.set(trackingSince, forKey: "trackingSince")
        if let data = preferences.data(forKey: "childHistory.v1") {
            childHistory = (try? JSONDecoder().decode([String: ShelfFile].self, from: data)) ?? [:]
        }
        self.captureDirectory = captureDirectory ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("文件暂存架", isDirectory: true)
        if let data = preferences.data(forKey: key) {
            do { files = try JSONDecoder().decode([ShelfFile].self, from: data) }
            catch { self.error = "无法读取已保存的文件列表。" }
        }
        if let data = preferences.data(forKey: collectionKey) {
            do {
                collections = try JSONDecoder().decode([ShelfCollection].self, from: data)
            } catch {
                collectionsReadable = false
                self.error = "无法读取分类，已暂停更改分类。"
            }
        }
        refresh()
    }

    func saveCollections(_ updated: [ShelfCollection]) throws {
        guard collectionsReadable else { throw ShelfIssue("无法读取原有分类。") }
        let data = try JSONEncoder().encode(updated)
        preferences.set(data, forKey: collectionKey)
        collections = updated
    }

    func refresh() {
        var resolved = files
        for index in resolved.indices { resolved[index].refresh() }
        if files != resolved { files = resolved; persist() }
    }

    func ordered(in period: ShelfPeriod, by order: ShelfOrder, at now: Date) -> [ShelfFile] {
        Self.sorted(files, in: period, by: order, at: now)
    }

    static func sorted(_ files: [ShelfFile], in period: ShelfPeriod, by order: ShelfOrder, at now: Date) -> [ShelfFile] {
        let cutoff = period.start(at: now)
        return files.filter { $0.latest >= cutoff }.map { ($0, $0.stats(in: period, at: now)) }.sorted { a, b in
            switch order {
            case .smart where a.1.score != b.1.score: return a.1.score > b.1.score
            case .frequent where a.1.count != b.1.count: return a.1.count > b.1.count
            default: return a.0.latest > b.0.latest
            }
        }.map { $0.0 }
    }

    @discardableResult func add(_ urls: [URL]) -> Bool {
        add(urls, collectionID: nil)
    }

    @discardableResult func add(_ urls: [URL], collectionID: UUID?) -> Bool {
        if let collectionID, collection(collectionID) == nil {
            error = "找不到该分类。"
            return false
        }
        refresh()
        let incoming = urls.filter { $0.isFileURL && FileManager.default.isReadableFile(atPath: $0.path) }.map(\.standardizedFileURL)
        let now = Date()
        var updated = files
        var additions: [ShelfFile] = []
        var seen = Set<String>()
        let positions = updated.enumerated().reduce(into: [String: Int]()) { result, entry in
            result[entry.element.location.resolvingSymlinksInPath().path] = entry.offset
        }
        var imported: [UUID] = []
        for url in incoming {
            let path = url.resolvingSymlinksInPath().path
            guard seen.insert(path).inserted else { continue }
            if let index = positions[path] {
                updated[index].addedAt = now
                imported.append(updated[index].id)
            } else {
                let file = ShelfFile(url, at: now)
                additions.append(file)
                imported.append(file.id)
            }
        }
        if let first = imported.first {
            files = additions + updated
            persist()
            if let collectionID {
                do { try assign(Set(imported), to: collectionID, in: collections) }
                catch { self.error = error.localizedDescription; return false }
            }
            lastImport = ShelfImport(fileID: first, time: now)
        }
        error = incoming.count < urls.count ? "部分路径无法读取，请检查文件是否还在原处。" : nil
        return !incoming.isEmpty
    }

    static func pathURL(_ line: String) -> URL? {
        var path = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.count >= 2, let first = path.first, first == "\"" || first == "'", path.last == first {
            path.removeFirst(); path.removeLast()
        }
        if path.hasPrefix("file://"), let url = URL(string: path), url.isFileURL,
           url.host == nil || url.host == "" || url.host == "localhost" { return url }
        guard path.hasPrefix("/") || path.hasPrefix("~/") else { return nil }
        path = (path as NSString).expandingTildeInPath
        if !FileManager.default.fileExists(atPath: path) {
            path = path.replacingOccurrences(of: "\\ ", with: " ")
        }
        return URL(fileURLWithPath: path)
    }

    @discardableResult func receive(_ pb: NSPasteboard, importWith handler: (([URL]) -> Bool)? = nil) -> Bool {
        let add = handler ?? self.add
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty { return add(urls) }
        if let type = pb.availableType(from: [.png, .tiff]), let bytes = pb.data(forType: type) {
            do {
                if let lastImage, lastImage.board == pb.name, lastImage.change == pb.changeCount,
                   FileManager.default.fileExists(atPath: lastImage.url.path) { return add([lastImage.url]) }
                guard let bitmap = NSBitmapImageRep(data: bytes),
                      let png = type == .png ? bytes : bitmap.representation(using: .png, properties: [:]) else {
                    error = "这张图片无法读取。"; return false
                }
                try FileManager.default.createDirectory(at: captureDirectory, withIntermediateDirectories: true)
                let stamp = DateFormatter()
                stamp.locale = Locale(identifier: "en_US_POSIX")
                stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
                let name = "粘贴图片 " + stamp.string(from: Date())
                var url = captureDirectory.appendingPathComponent(name + ".png")
                var index = 1
                while FileManager.default.fileExists(atPath: url.path) {
                    index += 1; url = captureDirectory.appendingPathComponent("\(name) (\(index)).png")
                }
                try png.write(to: url, options: .withoutOverwriting)
                lastImage = (pb.name, pb.changeCount, url)
                return add([url])
            } catch { self.error = "无法保存图片：\(error.localizedDescription)"; return false }
        }
        if let text = pb.string(forType: .string) {
            let lines = text.split(whereSeparator: \.isNewline)
            let paths = lines.compactMap { Self.pathURL(String($0)) }
            if !paths.isEmpty {
                let result = add(paths)
                if paths.count < lines.count { error = "部分内容不是本机文件路径。" }
                return result
            }
        }
        error = "请先复制截图、访达文件或本机文件路径。"
        return false
    }

    func recordUse(_ id: UUID, at now: Date = Date()) {
        guard let index = files.firstIndex(where: { $0.id == id }) else { return }
        recordActivity([files[index].location], at: now)
    }

    func isInfrequent(_ file: ShelfFile, at date: Date) -> Bool {
        let since = file.latest == .distantPast ? trackingSince : file.latest
        return date.timeIntervalSince(since) >= 30 * 86_400
    }

    func entries(_ urls: [URL]) -> [ShelfFile] {
        var roots: [String: ShelfFile] = [:]
        for file in files { roots[file.location.standardizedFileURL.resolvingSymlinksInPath().path] = file }
        return urls.map { url in
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            if var known = roots[path] ?? childHistory[path] {
                known.location = url
                return known
            }
            var item = ShelfFile(url, bookmark: false)
            item.location = url
            item.addedAt = nil
            return item
        }
    }

    func entry(_ url: URL) -> ShelfFile { entries([url])[0] }

    func recordActivity(_ urls: [URL], opened: URL? = nil, at now: Date = Date()) {
        let paths = Set(urls.map { $0.standardizedFileURL.resolvingSymlinksInPath().path })
        let openedPath = opened?.standardizedFileURL.resolvingSymlinksInPath().path
        guard !paths.isEmpty else { return }
        func note(_ file: inout ShelfFile) {
            file.recentUses = (file.recentUses ?? []).filter { $0 >= ShelfPeriod.month.start(at: now) } + [now]
            file.lastUsedAt = now
            file.totalUses = (file.totalUses ?? 0) + 1
            if file.location.standardizedFileURL.resolvingSymlinksInPath().path == openedPath { file.lastOpenedAt = now }
        }
        var roots = files
        let rootPaths = Set(roots.map { $0.location.standardizedFileURL.resolvingSymlinksInPath().path })
        for i in roots.indices {
            let path = roots[i].location.standardizedFileURL.resolvingSymlinksInPath().path
            if paths.contains(path) || paths.contains(where: { $0.hasPrefix(path + "/") }) { note(&roots[i]) }
        }
        for path in paths.subtracting(rootPaths) {
            var item = childHistory[path] ?? ShelfFile(URL(fileURLWithPath: path), bookmark: false)
            if childHistory[path] == nil { item.addedAt = nil }
            note(&item)
            childHistory[path] = item
        }
        files = roots
        persist()
    }

    func copy(_ file: ShelfFile, pathOnly: Bool, to board: NSPasteboard = .general) {
        guard file.available else { error = "文件已移走或无法读取。"; return }
        board.clearContents()
        let ok = pathOnly ? board.setString(file.location.path, forType: .string) : board.writeObjects([file.location as NSURL])
        if ok { recordUse(file.id) } else { error = "未能写入剪贴板。" }
    }

    func remove(_ ids: Set<UUID>) {
        if !collections.isEmpty {
            do { try assign(ids, to: nil, in: collections) }
            catch { self.error = error.localizedDescription; return }
        }
        files.removeAll { ids.contains($0.id) }
        persist()
    }

    private func persist() {
        do {
            preferences.set(try JSONEncoder().encode(files), forKey: key)
            preferences.set(try JSONEncoder().encode(childHistory), forKey: "childHistory.v1")
        }
        catch { self.error = "暂存列表保存失败。" }
    }
}
