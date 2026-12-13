import AppKit

// Run with ./check.sh on a Mac with the Command Line Tools.
@main
enum TransferTests {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("带空格的 文件.txt")
        try Data("shelf fixture".utf8).write(to: url)
        let suite = UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let store = ShelfStore(prefs)
        let input = NSPasteboard.withUniqueName()
        defer { input.releaseGlobally() }
        precondition(input.writeObjects([url as NSURL]))
        precondition(store.receive(input) && store.receive(input))
        precondition(store.files.count == 1)
        for _ in 0..<2 {
            let destination = NSPasteboard.withUniqueName()
            defer { destination.releaseGlobally() }
            precondition(destination.writeObjects([store.files[0].pasteboardWriter!]))
            let urls = destination.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as! [URL]
            let contents = try String(contentsOf: urls[0], encoding: .utf8)
            precondition(contents == "shelf fixture")
        }
        let moved = dir.appendingPathComponent("已改名.txt")
        try fm.moveItem(at: url, to: moved)
        let restored = ShelfStore(prefs)
        precondition(restored.files[0].location.lastPathComponent == moved.lastPathComponent)
        restored.remove([restored.files[0].id])
        precondition(ShelfStore(prefs).files.isEmpty && fm.fileExists(atPath: moved.path))
        input.clearContents()
        input.setString("only text", forType: .string)
        precondition(!store.receive(input))
        precondition(!store.add([url]) && ShelfFile(url).pasteboardWriter == nil)
        prefs.removePersistentDomain(forName: suite)
        try testPasting(dir, preferences: prefs)
        try testRanking(dir, preferences: prefs)
        try testDirectories(dir, preferences: prefs)
        try testMixedDrag(dir, preferences: prefs)
        try await testMedia(dir, preferences: prefs)
        try testCollections(dir)
        let settings = ShelfSettings(defaults: prefs)
        precondition(settings.transparency == 10)
        for percent in [0.0, 64.0, 100.0] {
            settings.transparency = percent
            precondition(ShelfSettings(defaults: prefs).transparency == percent)
        }
        print("PASS: transparency preference round trip, including both endpoints")
        print("PASS: paste PNG/TIFF, local paths/URLs, duplicates, file ownership, usage, rolling windows and legacy records")
        print("PASS: native file URLs, repeat drag, deduplication, restart, rename, removal, missing file, text rejection")
    }
    static func testPasting(_ dir: URL, preferences: UserDefaults) throws {
        let fm = FileManager.default
        let store = ShelfStore(preferences, captureDirectory: dir.appendingPathComponent("images"))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let url = dir.appendingPathComponent("Python 和 Kafka.md")
        try Data("文档".utf8).write(to: url)
        for path in [url.path, url.absoluteString, "\""+url.path+"\"", url.path.replacingOccurrences(of: " ", with: "\\ ")] {
            board.clearContents()
            board.setString(path, forType: .string)
            let ok = store.receive(board)
            precondition(ok && store.files.count == 1, "input=\(path) ok=\(ok) paths=\(store.files.map { $0.location.path }) error=\(store.error ?? "-")")
        }
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 17, pixelsHigh: 13, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for format: NSPasteboard.PasteboardType in [.tiff, .png] {
            board.clearContents()
            board.setData(bitmap.representation(using: format == .tiff ? .tiff : .png, properties: [:])!, forType: format)
            precondition(store.receive(board))
            let image = store.files[0]
            precondition(store.receive(board) && store.files[0].id == image.id)
            let data = try Data(contentsOf: image.location)
            precondition(data.starts(with: [137,80,78,71,13,10,26,10]) && NSBitmapImageRep(data: data)?.pixelsWide == 17)
            store.copy(image, pathOnly: false, to: board)
            precondition(store.files[0].totalUses == 1 && store.receive(board))
            store.copy(image, pathOnly: true, to: board)
            precondition(store.files[0].totalUses == 2 && board.string(forType: .string) == image.location.path)
            store.remove([image.id])
            precondition(fm.fileExists(atPath: image.location.path))
        }
        precondition(ShelfStore(preferences).files.count == 1)
    }

    static func testRanking(_ dir: URL, preferences: UserDefaults) throws {
        let now = Date()
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
        let base = dir.appendingPathComponent("old")
        let a = ShelfFile(base, at: ago(50))
        let b = ShelfFile(dir.appendingPathComponent("B"), at: ago(10))
        let c = ShelfFile(dir.appendingPathComponent("C"), at: ago(20))
        preferences.set(try JSONEncoder().encode([b, a, c]), forKey: "fileBookmarks.v1")
        let store = ShelfStore(preferences)
        store.recordUse(a.id, at: ago(40)); store.recordUse(a.id, at: ago(12))
        store.recordUse(b.id, at: ago(2))
        store.recordUse(b.id, at: ago(1))
        store.recordUse(c.id, at: now)
        let week = store.ordered(in: .week, by: .smart, at: now)
        precondition(week.map(\.id) == [b.id, c.id])
        precondition(store.ordered(in: .month, by: .recent, at: now).map(\.id) == [c.id, b.id, a.id])
        let old = store.files.first { $0.id == a.id }!
        precondition(old.stats(in: .month, at: now).count == 1 && old.stats(in: .all, at: now).count == 2)
        precondition(store.ordered(in: .month, by: .frequent, at: now).first?.id == b.id)
        struct OriginalFile: Codable { let id: UUID; let location: URL; let bookmark: Data? }
        preferences.set(try JSONEncoder().encode([OriginalFile(id: a.id, location: a.location, bookmark: nil)]), forKey: "fileBookmarks.v1")
        let migrated = ShelfStore(preferences)
        precondition(migrated.ordered(in: .all, by: .smart, at: now).first?.id == a.id)
        precondition(migrated.files[0].totalUses == nil && migrated.files[0].addedAt == nil)
    }
    static func testDirectories(_ base: URL, preferences: UserDefaults) throws {
        let fm = FileManager.default
        let folder = base.appendingPathComponent("附件", isDirectory: true)
        let sub = folder.appendingPathComponent("子目录", isDirectory: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        let sample = sub.appendingPathComponent("参考.txt")
        try Data("v1".utf8).write(to: sample)
        try Data().write(to: folder.appendingPathComponent(".hidden"))
        try fm.createSymbolicLink(at: sub.appendingPathComponent("loop"), withDestinationURL: folder)
        let flattened = try ShelfDirectory.attachments(for: [folder, sample])
        precondition(flattened.count == 1 && flattened[0].resolvingSymlinksInPath().path == sample.resolvingSymlinksInPath().path, "files: \(flattened)")
        try ShelfDirectory.copy([sample], into: folder)
        try ShelfDirectory.copy([sample], into: folder)
        precondition(fm.fileExists(atPath: folder.appendingPathComponent("参考 (2).txt").path))
        do { try ShelfDirectory.copy([folder], into: sub); preconditionFailure("recursive copy") } catch is ShelfIssue {}
        let now = Date()
        let cold = ShelfFile(folder, at: now.addingTimeInterval(-31 * 86400))
        preferences.set(try JSONEncoder().encode([cold]), forKey: "fileBookmarks.v1")
        let store = ShelfStore(preferences)
        precondition(store.isInfrequent(store.files[0], at: now))
        store.recordActivity([folder, sample, sample], opened: sample, at: now)
        precondition(!store.isInfrequent(store.files[0], at: now))
        precondition(store.files[0].totalUses == 1 && store.files[0].lastOpenedAt == nil)
        let child = ShelfStore(preferences).entry(sample)
        precondition(child.lastOpenedAt == now && child.totalUses == 1)
        print("PASS: recursive attachment deduplication, symlink loop, copy collisions, inactive folder restoration and opening history")
    }
    @MainActor static func testMedia(_ dir: URL, preferences: UserDefaults) async throws {
        let fm = FileManager.default
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let movie = dir.appendingPathComponent("演示 01.mp4")
        let audio = dir.appendingPathComponent("录音 01.m4a")
        let other = dir.appendingPathComponent("数据.customformat")
        try fm.copyItem(at: fixtures.appendingPathComponent("preview.mp4"), to: movie)
        try fm.copyItem(at: fixtures.appendingPathComponent("tone.m4a"), to: audio)
        try Data([1, 2, 3, 4]).write(to: other)

        let browser = ShelfBrowser(store: ShelfStore(preferences))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let files = [movie, audio, other]
        precondition(board.writeObjects(files.map { $0 as NSURL }))
        precondition(browser.receive(board, into: nil))
        let rows = browser.store.files.map(\.location)
        precondition(Set(files).isSubset(of: Set(rows)))
        let videoPreview = await FilePreview.load(movie)
        let soundPreview = await FilePreview.load(audio)
        precondition(videoPreview.image != nil && videoPreview.duration == "0:01")
        precondition(soundPreview.mediaSymbol == "waveform" && soundPreview.duration == "0:01")
        board.clearContents()
        board.setString(audio.path, forType: .string)
        precondition(browser.receive(board, into: nil))

        browser.selectAll(files)
        let handle = FileHandleView()
        handle.file = browser.store.entry(movie)
        handle.visible = rows
        handle.browser = browser
        handle.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        let payload = try handle.dragPayload()
        board.clearContents()
        precondition(board.writeObjects(payload.attachments.map { $0 as NSURL }))
        let received = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as! [URL]
        precondition(received.count == files.count && Set(received) == Set(files))
        print("PASS: MP4 thumbnail, M4A duration, file/path import and native group drag payload with an unknown file type")
    }

    @MainActor static func testCollections(_ base: URL) throws {
        let suite = UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let folder = base.appendingPathComponent("原图", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 17, pixelsHigh: 13, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = bitmap.representation(using: .png, properties: [:])!
        let images = (1...12).map { folder.appendingPathComponent("科研配图 \($0).png") }
        for image in images { try png.write(to: image) }
        let other = folder.appendingPathComponent("保留在首页.txt")
        try Data("text".utf8).write(to: other)
        let store = ShelfStore(prefs)
        precondition(store.add([other]))
        precondition(store.add(images))
        precondition(Set(store.recentBatch(in: store.unfiled)) == Set(images))
        let usedID = store.entry(images[0]).id
        store.recordUse(usedID)
        let browser = ShelfBrowser(store: store)
        let empty = try browser.createCollection(named: "候选", moving: [])
        precondition(store.members(of: empty).isEmpty && store.unfiled.count == 13)
        browser.go(.home)
        let visible = [other] + images
        browser.select(images[0], flags: [], visible: visible)
        browser.select(images[11], flags: .shift, visible: visible)
        let selected = visible.filter(browser.selection.contains)
        precondition(selected == images)
        let research = try browser.createCollection(named: "科研配图", moving: selected)
        precondition(store.unfiled.map(\.location) == [other])
        precondition(Set(store.members(of: research).map(\.location)) == Set(images))
        precondition(store.recentBatch(in: store.unfiled).isEmpty)
        let outbound = try ShelfDirectory.attachments(for: store.members(of: research).map(\.location))
        precondition(Set(outbound) == Set(images) && outbound.count == 12)
        for invalid in ["   ", "科研配图"] {
            do {
                _ = try browser.createCollection(named: invalid, moving: [other])
                preconditionFailure("Invalid collection name accepted")
            } catch {
                precondition(store.collections.count == 2 && store.unfiled.map(\.location) == [other])
            }
        }
        try browser.renameCollection(empty, to: "待整理")
        let restored = ShelfStore(prefs)
        precondition(restored.collections.first { $0.id == empty }?.name == "待整理")
        precondition(restored.members(of: research).count == 12 && restored.unfiled.map(\.location) == [other])
        let reopened = ShelfBrowser(store: restored)
        reopened.enterCollection(research)
        precondition(reopened.move([images[0], images[1]], to: empty))
        precondition(restored.members(of: empty).count == 2 && restored.members(of: research).count == 10)
        reopened.go(.home)
        reopened.enterCollection(empty)
        precondition(reopened.move([images[0]], to: nil))
        precondition(Set(restored.unfiled.map(\.location)) == [other, images[0]])

        let extra = folder.appendingPathComponent("补图.png")
        try png.write(to: extra)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        precondition(board.writeObjects([images[0], images[1], extra].map { $0 as NSURL }))
        precondition(reopened.importToCollection(board, id: empty))
        precondition(reopened.importToCollection(board, id: empty))
        precondition(restored.files.count == 14 && restored.members(of: empty).count == 3)
        precondition(restored.unfiled.map(\.location) == [other])
        reopened.dissolveCollection(empty)
        precondition(reopened.canUndoGrouping && restored.unfiled.count == 4)
        reopened.undoGrouping()
        precondition(restored.members(of: empty).count == 3 && !reopened.canUndoGrouping)
        reopened.dissolveCollection(empty)
        reopened.dissolveCollection(research)
        let result = ShelfStore(prefs)
        precondition(result.collections.isEmpty && result.unfiled.count == 14)
        precondition(result.entry(images[0]).id == usedID && result.entry(images[0]).totalUses == 1)
        precondition(result.files.filter { ($0.totalUses ?? 0) > 0 }.count == 1)
        for image in images + [extra] {
            let data = try Data(contentsOf: image)
            precondition(data == png)
        }
        print("PASS: 12-image selection, empty and populated collections, rename, validation, restart, moves, import, deduplication, dissolve, original files and counts")
    }

    @MainActor static func testMixedDrag(_ base: URL, preferences: UserDefaults) throws {
        let folder = base.appendingPathComponent("00 子目录", isDirectory: true)
        let nested = folder.appendingPathComponent("第二层", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let one = folder.appendingPathComponent("图1.txt")
        let two = nested.appendingPathComponent("图2.txt")
        let outside = base.appendingPathComponent("资料-001.txt")
        for url in [one, two, outside] { try Data(url.lastPathComponent.utf8).write(to: url) }
        let browser = ShelfBrowser(store: ShelfStore(preferences))
        let visible = [folder, outside, one]
        let handles = visible.map { url -> FileHandleView in
            let view = FileHandleView()
            view.browser = browser
            view.file = ShelfFile(url)
            view.visible = visible
            return view
        }
        func mouse(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                               context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        for order in [[0, 1], [1, 0]] {
            for (step, index) in order.enumerated() {
                let flags: NSEvent.ModifierFlags = step == 0 ? [] : .command
                handles[index].mouseDown(with: mouse(.leftMouseDown, flags))
                handles[index].mouseUp(with: mouse(.leftMouseUp, flags))
            }
            for start in [0, 1] {
                for flags: NSEvent.ModifierFlags in [[], .command] {
                    handles[start].mouseDown(with: mouse(.leftMouseDown, flags))
                    let payload = try handles[start].dragPayload()
                    precondition(Set(payload.sources) == Set([folder,outside]))
                    let board = NSPasteboard.withUniqueName()
                    defer { board.releaseGlobally() }
                    precondition(board.writeObjects(payload.attachments.map { $0 as NSURL }))
                    let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as! [URL]
                    precondition(urls.count == 3 && Set(urls.map(\.lastPathComponent)) == Set([one,two,outside].map(\.lastPathComponent)))
                    for url in urls {
                        let text = try String(contentsOf: url, encoding: .utf8)
                        precondition(text == url.lastPathComponent)
                    }
                }
            }
        }
        print("PASS: mixed folder/file Command selection in either order, dragging from either card, including while holding Command")
    }
}
