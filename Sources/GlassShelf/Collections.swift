import Foundation

/// A shelf collection refers to stable bookmark IDs. It never owns files on disk.
struct ShelfCollection: Identifiable, Equatable, Codable {
    let id: UUID
    var name: String
    var memberIDs: [UUID]
}

extension ShelfStore {
    var unfiled: [ShelfFile] {
        let assigned = Set(collections.flatMap(\.memberIDs))
        return files.filter { !assigned.contains($0.id) }
    }

    func collection(_ id: UUID) -> ShelfCollection? {
        collections.first { $0.id == id }
    }

    func members(of id: UUID) -> [ShelfFile] {
        guard let collection = collection(id) else { return [] }
        let ids = Set(collection.memberIDs)
        return files.filter { ids.contains($0.id) }
    }

    func recentBatch(in visible: [ShelfFile]) -> [URL] {
        guard let latest = files.compactMap(\.addedAt).max() else { return [] }
        let batch = visible.filter { $0.addedAt == latest }
        return batch.count > 1 ? batch.map(\.location) : []
    }

    private func checkedName(_ raw: String, excluding id: UUID? = nil) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ShelfIssue("请填写分类名称。") }
        guard name.count <= 80 else { throw ShelfIssue("分类名称最多 80 个字。") }
        guard !collections.contains(where: {
            $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }) else { throw ShelfIssue("已有同名分类。") }
        return name
    }

    private func fileIDs(for urls: [URL]) throws -> Set<UUID> {
        let requested = Set(urls.map(\.standardizedFileURL))
        let matching = files.filter { requested.contains($0.location) }
        guard matching.count == requested.count else { throw ShelfIssue("部分项目已移出暂存架，请重新选择。") }
        return Set(matching.map(\.id))
    }

    func createCollection(named raw: String, moving urls: [URL]) throws -> UUID {
        let name = try checkedName(raw)
        let item = ShelfCollection(id: UUID(), name: name, memberIDs: [])
        var updated = collections
        updated.insert(item, at: 0)
        try assign(fileIDs(for: urls), to: item.id, in: updated)
        return item.id
    }

    func renameCollection(_ id: UUID, to name: String) throws {
        var updated = collections
        guard let index = updated.firstIndex(where: { $0.id == id }) else { throw ShelfIssue("找不到该分类。") }
        updated[index].name = try checkedName(name, excluding: id)
        try saveCollections(updated)
    }

    func move(_ urls: [URL], to id: UUID?) throws {
        try assign(fileIDs(for: urls), to: id, in: collections)
    }

    func assign(_ ids: Set<UUID>, to id: UUID?, in original: [ShelfCollection]) throws {
        var updated = original
        if let id, !updated.contains(where: { $0.id == id }) { throw ShelfIssue("找不到该分类。") }
        for index in updated.indices {
            updated[index].memberIDs.removeAll { ids.contains($0) }
            if updated[index].id == id {
                updated[index].memberIDs += files.compactMap { ids.contains($0.id) ? $0.id : nil }
            }
        }
        try saveCollections(updated)
    }
}
