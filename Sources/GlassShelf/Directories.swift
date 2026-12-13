import Foundation

struct ShelfIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum ShelfDirectory {
    static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isRegularFileKey]

    static func children(of folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                    options: .skipsHiddenFiles).sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    static func isFolder(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: keys)
        return v?.isDirectory == true && v?.isPackage != true && v?.isSymbolicLink != true
    }

    static func attachments(for sources: [URL]) throws -> [URL] {
        var result: [URL] = []
        var pending = Array(sources.reversed())
        var seen = Set<String>()
        while let url = pending.popLast() {
            let info = try url.resourceValues(forKeys: keys)
            if info.isSymbolicLink == true || info.isPackage == true { continue }
            guard seen.insert(url.standardizedFileURL.resolvingSymlinksInPath().path).inserted else { continue }
            if info.isDirectory == true {
                pending.append(contentsOf: try children(of: url).reversed())
            } else if info.isRegularFile == true {
                guard FileManager.default.isReadableFile(atPath: url.path) else { throw ShelfIssue("无法读取 \(url.lastPathComponent)") }
                result.append(url)
            }
        }
        guard !result.isEmpty else { throw ShelfIssue("所选项目中没有可作为附件的普通文件。") }
        return result
    }

    /// Copy through a private staging directory. A conflicting name never replaces a destination file.
    static func copy(_ sources: [URL], into folder: URL) throws {
        let fm = FileManager.default
        let dest = folder.resolvingSymlinksInPath().standardizedFileURL
        guard isFolder(dest) else { throw ShelfIssue("目标文件夹不可用。") }
        let staging = dest.appendingPathComponent(".shelf-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        for source in sources {
            let origin = source.resolvingSymlinksInPath().standardizedFileURL
            guard dest.path != origin.path, !dest.path.hasPrefix(origin.path + "/") else {
                throw ShelfIssue("无法将文件夹复制到它自己或它的子目录。")
            }
            let target = dest.appendingPathComponent(source.lastPathComponent)
            if target.standardizedFileURL.path == origin.path { continue }
            let temporary = staging.appendingPathComponent(UUID().uuidString)
            try fm.copyItem(at: source, to: temporary)
            let ext = source.pathExtension
            let base = source.deletingPathExtension().lastPathComponent
            var candidate = target
            var suffix = 1
            while true {
                do { try fm.moveItem(at: temporary, to: candidate); break }
                catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                    suffix += 1
                    candidate = dest.appendingPathComponent("\(base) (\(suffix))" + (ext.isEmpty ? "" : "." + ext))
                }
            }
        }
    }
}
