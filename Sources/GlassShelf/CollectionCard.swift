import SwiftUI

struct CollectionCard: View {
    let collection: ShelfCollection
    @ObservedObject var store: ShelfStore
    @ObservedObject var browser: ShelfBrowser
    @State private var hovered = false
    @State private var targeted = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let members = store.members(of: collection.id)
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .bottom) {
                FolderBack().overlay(FolderShape().fill(.blue.opacity(0.52)))
                ForEach(Array(members.prefix(2).enumerated()), id: \.element.id) { index, file in
                    CollectionSheet(url: file.location)
                        .rotationEffect(.degrees(index == 0 ? -6 : 4))
                        .offset(x: index == 0 ? -3 : 3, y: (hovered || targeted) && !reduced ? -15 : -10)
                }
                FolderPocket()
                    .overlay(FolderShape().fill(.blue.opacity(0.26)))
                    .frame(height: 23)
            }
            .frame(width: 68, height: 43)
            .frame(maxWidth: .infinity).frame(height: 49)
            Text(collection.name).font(.system(size: 12, weight: .medium))
                .lineLimit(2, reservesSpace: true).frame(maxWidth: .infinity, alignment: .leading)
            Text("分类 · \(members.count) 项").font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: 10).fill(.blue.opacity(targeted ? 0.19 : hovered ? 0.105 : 0.05))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10).strokeBorder(.blue.opacity(targeted ? 1 : 0.23), lineWidth: targeted ? 1.6 : 0.65)
            CollectionHandle(collection: collection, browser: browser, highlight: { targeted = $0 })
                .accessibilityHidden(true)
        }
        .overlay(alignment: .bottomTrailing) {
            Menu {
                ForEach(CollectionAction.allCases, id: \.self) { action in
                    Button(action.rawValue) { action.perform(on: collection.id, in: browser) }
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 10, weight: .semibold)).frame(width: 21, height: 18)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .padding(.trailing, 4).padding(.bottom, 2).accessibilityLabel("\(collection.name) 的操作")
        }
        .onHover { hovered = $0 }
        .animation(reduced ? nil : .easeOut(duration: 0.15), value: hovered || targeted)
        .accessibilityAction(named: Text("打开分类")) { browser.enterCollection(collection.id) }
    }
}

private struct CollectionSheet: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 4).fill(.background)
            .overlay {
                if let image { Image(nsImage: image).resizable().scaledToFit().padding(2) }
            }
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.primary.opacity(0.13), lineWidth: 0.6))
            .frame(width: 52, height: 32)
            .task(id: url) {
                let preview = await Task.detached(priority: .utility) { await FilePreview.load(url) }.value
                if !Task.isCancelled { image = preview.image ?? NSWorkspace.shared.icon(forFile: url.path) }
            }
    }
}

private enum CollectionAction: String, CaseIterable {
    case open = "打开分类"
    case rename = "重命名…"
    case dissolve = "解散分类并保留文件"

    @MainActor func perform(on id: UUID, in browser: ShelfBrowser) {
        switch self {
        case .open: browser.enterCollection(id)
        case .rename: browser.requestRename(id)
        case .dissolve: browser.dissolveCollection(id)
        }
    }
}

private struct CollectionHandle: NSViewRepresentable {
    let collection: ShelfCollection
    let browser: ShelfBrowser
    let highlight: (Bool) -> Void

    func makeNSView(context: Context) -> CollectionHandleView {
        let view = CollectionHandleView()
        view.registerForDraggedTypes(acceptedTypes)
        return view
    }

    func updateNSView(_ view: CollectionHandleView, context: Context) {
        view.collectionID = collection.id
        view.browser = browser
        view.highlight = highlight
        view.toolTip = collection.name
    }
}

final class CollectionHandleView: NSView, NSDraggingSource {
    var collectionID: UUID!
    var browser: ShelfBrowser!
    var highlight: ((Bool) -> Void)?
    private var start: NSPoint?
    private var activity: [URL] = []

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        start = event.locationInWindow
        window?.makeKey()
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        if bounds.contains(convert(event.locationInWindow, from: nil)) { browser.enterCollection(collectionID) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }
        self.start = nil
        let members = browser.store.members(of: collectionID).map(\.location)
        guard !members.isEmpty else { return }
        do {
            let files = try ShelfDirectory.attachments(for: members)
            activity = members + files
            beginFileDrag(files, event: event)
        } catch { browser.store.error = error.localizedDescription }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if !operation.isEmpty { browser.store.recordActivity(activity) }
        activity = []
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !(sender.draggingSource is CollectionHandleView),
              sender.draggingPasteboard.availableType(from: acceptedTypes) != nil else { return [] }
        highlight?(true)
        return sender.draggingSource is FileHandleView ? .move : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { highlight?(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { highlight?(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlight?(false)
        if let source = sender.draggingSource as? FileHandleView {
            return browser.move(source.sources, to: collectionID)
        }
        guard !(sender.draggingSource is CollectionHandleView) else { return false }
        return browser.importToCollection(sender.draggingPasteboard, id: collectionID)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let id = collectionID!, browser = self.browser!
        for action in CollectionAction.allCases {
            menu.addItem(ActionItem(action.rawValue) { action.perform(on: id, in: browser) })
        }
        return menu
    }
}
