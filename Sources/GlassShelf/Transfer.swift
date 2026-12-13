import SwiftUI
import AppKit

let acceptedTypes: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff, .string]

final class DropSurface: NSView {
    let browser: ShelfBrowser
    override var acceptsFirstResponder: Bool { true }
    init(browser: ShelfBrowser) {
        self.browser = browser
        super.init(frame: .zero)
        registerForDraggedTypes(acceptedTypes)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !(sender.draggingSource is FileHandleView), !(sender.draggingSource is CollectionHandleView),
              sender.draggingPasteboard.availableType(from: acceptedTypes) != nil else { return [] }
        browser.store.receiving = true
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { browser.store.receiving = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { browser.store.receiving = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        browser.store.receiving = false
        return browser.receive(sender.draggingPasteboard, at: browser.current)
    }
}

final class ActionItem: NSMenuItem {
    let perform: () -> Void
    init(_ title: String, perform: @escaping () -> Void) {
        self.perform = perform
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc func run() { perform() }
}

extension NSDraggingSource where Self: NSView {
    func beginFileDrag(_ files: [URL], event: NSEvent) {
        guard let first = files.first else { return }
        let point = convert(event.locationInWindow, from: nil)
        let frame = NSRect(x: point.x - 17, y: point.y - 17, width: 34, height: 34)
        let image = NSWorkspace.shared.icon(forFile: first.path)
        let items = files.map { url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(frame, contents: image)
            return item
        }
        beginDraggingSession(with: items, event: event, source: self).draggingFormation = .pile
    }
}

final class FileHandleView: NSView, NSDraggingSource {
    var browser: ShelfBrowser!
    var file: ShelfFile!
    var visible: [URL] = []
    var details: (() -> Void)?
    var highlight: ((Bool) -> Void)?
    var acceptsFolderDrop = false {
        didSet {
            guard oldValue != acceptsFolderDrop else { return }
            if acceptsFolderDrop { registerForDraggedTypes(acceptedTypes) } else { unregisterDraggedTypes() }
        }
    }
    private(set) var sources: [URL] = []
    private var delivered: [URL] = []
    // Keep the group from the original press even if a grid update happens during the gesture.
    private var pressedGroup: [URL] = []
    private var openOnRelease = false
    private var start: NSPoint?
    private var selectionOnRelease: NSEvent.ModifierFlags?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        start = event.locationInWindow
        window?.makeKey()
        window?.makeFirstResponder(self)
        let modified = !event.modifierFlags.intersection([.shift,.command]).isEmpty
        if browser.selection.contains(file.location) && !event.modifierFlags.contains(.shift) {
            selectionOnRelease = event.modifierFlags
        } else {
            selectionOnRelease = nil
            browser.select(file.location, flags: event.modifierFlags, visible: visible)
        }
        pressedGroup = visible.filter(browser.selection.contains)
        openOnRelease = !modified && event.clickCount == 2 && pressedGroup.count == 1
    }

    func dragPayload() throws -> (sources: [URL], attachments: [URL]) {
        guard !pressedGroup.isEmpty else { throw ShelfIssue("请先选择文件或文件夹。") }
        return (pressedGroup, try ShelfDirectory.attachments(for: pressedGroup))
    }
    override var acceptsFirstResponder: Bool { true }
    override func scrollWheel(with event: NSEvent) {
        if let scroll = enclosingScrollView { scroll.scrollWheel(with: event) }
        else { super.scrollWheel(with: event) }
    }
    override func mouseUp(with event: NSEvent) {
        if openOnRelease { browser.open(file) }
        else if let selectionOnRelease { browser.select(file.location, flags: selectionOnRelease, visible: visible) }
        start = nil
        pressedGroup = []
        selectionOnRelease = nil
        openOnRelease = false
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }
        self.start = nil
        selectionOnRelease = nil
        openOnRelease = false
        do {
            (sources, delivered) = try dragPayload()
            beginFileDrag(delivered, event: event)
        } catch { browser.store.error = error.localizedDescription }
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.copy, .move] : .copy
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if !operation.isEmpty && !operation.contains(.move) { browser.store.recordActivity(sources + delivered) }
        sources = []; delivered = []
    }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsFolderDrop, !(sender.draggingSource is CollectionHandleView), sender.draggingPasteboard.availableType(from: acceptedTypes) != nil else { return [] }
        if let source = sender.draggingSource as? FileHandleView, source.sources.contains(where: {
            file.location.path == $0.path || file.location.path.hasPrefix($0.path + "/") || $0.deletingLastPathComponent().path == file.location.path
        }) { return [] }
        highlight?(true)
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { highlight?(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { highlight?(false) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlight?(false)
        if let source = sender.draggingSource as? FileHandleView {
            return browser.add(source.sources, to: file.location)
        }
        return browser.receive(sender.draggingPasteboard, into: file.location)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let group = browser.group(for: file.location, visible: visible)
        let browser = self.browser!, file = self.file!
        let menu = NSMenu()
        if group.count == 1 {
            menu.addItem(ActionItem(acceptsFolderDrop ? "进入文件夹" : "打开文件") { browser.open(file) })
            menu.addItem(ActionItem("详情与使用记录") { [weak self] in self?.details?() })
            menu.addItem(.separator())
        }
        let suffix = group.count > 1 ? "（\(group.count) 项）" : ""
        if browser.current.folder == nil {
            menu.addItem(ActionItem("用所选项目新建分类…" + suffix) {
                browser.editor = CollectionEditor(items: group)
            })
            let destinations = browser.store.collections.filter { $0.id != browser.current.collectionID }
            if !destinations.isEmpty || browser.current.collectionID != nil {
                let moveMenu = NSMenu()
                if browser.current.collectionID != nil {
                    moveMenu.addItem(ActionItem("暂存架首页") { browser.move(group, to: nil) })
                }
                for item in destinations {
                    moveMenu.addItem(ActionItem(item.name) { browser.move(group, to: item.id) })
                }
                let move = menu.addItem(withTitle: "移到" + suffix, action: nil, keyEquivalent: "")
                move.submenu = moveMenu
            }
            menu.addItem(.separator())
        }
        menu.addItem(ActionItem("复制文件" + suffix) { browser.copy(group, paths: false) })
        menu.addItem(ActionItem("复制路径" + suffix) { browser.copy(group, paths: true) })
        menu.addItem(ActionItem("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting(group) })
        if browser.current.folder == nil {
            menu.addItem(.separator())
            menu.addItem(ActionItem("移出暂存架" + suffix) {
                let selected = Set(group)
                browser.store.remove(Set(browser.store.files.filter { selected.contains($0.location) }.map(\.id)))
            })
        }
        return menu
    }
}

struct FileDragHandle: NSViewRepresentable {
    let file: ShelfFile
    let browser: ShelfBrowser
    let visible: [URL]
    let folder: Bool
    let details: () -> Void
    let highlight: (Bool) -> Void
    func makeNSView(context: Context) -> FileHandleView { FileHandleView() }
    func updateNSView(_ view: FileHandleView, context: Context) {
        view.file = file; view.browser = browser; view.visible = visible
        view.acceptsFolderDrop = folder; view.details = details; view.highlight = highlight
        view.toolTip = file.location.path
    }
}

final class GripView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}
struct WindowGrip: NSViewRepresentable {
    func makeNSView(context: Context) -> GripView { GripView() }
    func updateNSView(_ view: GripView, context: Context) {}
}
