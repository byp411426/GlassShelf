import SwiftUI
import HotKey
import Carbon
import Combine

final class ShelfPanel: NSPanel {
    var pasteFiles: (() -> Void)?

    private func handle(_ event: NSEvent) -> Bool {
        guard isKeyWindow else { return false }
        if event.modifierFlags.intersection([.command, .option, .shift, .control]) == [.command, .shift],
           event.charactersIgnoringModifiers?.lowercased() == "n" {
            NotificationCenter.default.post(name: .shelfNewCollection, object: self)
            return true
        }
        if event.keyCode == 53 { orderOut(nil); return true }
        guard !(firstResponder is NSTextView),
              event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "v": pasteFiles?()
        case "a": NotificationCenter.default.post(name: .shelfSelectAll, object: self)
        case "c": NotificationCenter.default.post(name: .shelfCopy, object: self)
        default: return false
        }
        return true
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { handle(event) || super.performKeyEquivalent(with: event) }
    override func keyDown(with event: NSEvent) { if !handle(event) { super.keyDown(with: event) } }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { orderOut(sender) }
}

@MainActor
final class ShelfApp: NSObject, NSApplicationDelegate {
    let store = ShelfStore()
    lazy var browser = ShelfBrowser(store: store)
    var panel: ShelfPanel!
    private var status: NSStatusItem!
    private let settings = ShelfSettings()
    private var glassUpdates: AnyCancellable?
    private var shortcut: HotKey?
    private var picker: NSOpenPanel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        settings.configureLoginOnFirstLaunch()
        buildPanel()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = status.button {
            button.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "文件暂存架")
            button.toolTip = "文件暂存架  \(ShelfSettings.shortcutLabel) · 右键打开菜单"
            button.target = self
            button.action = #selector(statusClick)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        shortcut = HotKey(key: .t, modifiers: [.command, .option])
        shortcut?.keyDownHandler = { [weak self] in self?.toggle() }
        NSApp.servicesProvider = self
        let launch = NSAppleEventManager.shared().currentAppleEvent
        let loginItem = launch?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
            || launch?.paramDescriptor(forKeyword: keyAELaunchedAsLogInItem) != nil
        if !loginItem { show() }
    }

    private func buildPanel() {
        panel = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: 612, height: 448),
                           styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        panel.title = "文件暂存架"
        panel.setAccessibilityLabel("文件暂存架")
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.minSize = NSSize(width: 458, height: 310)
        panel.pasteFiles = { [weak self] in
            guard let self else { return }
            self.browser.receive(.general, at: self.browser.current)
        }
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none

        let content = DropSurface(browser: browser)
        let host = NSHostingView(rootView: ShelfView(store: store, browser: browser, settings: settings,
            choose: { [weak self] in self?.chooseFiles() }, hide: { [weak self] in self?.panel.orderOut(nil) }))
        host.sizingOptions = []
        let backdrop: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 21
            glass.contentView = NSView()
            backdrop = glass
        } else {
            let blur = NSVisualEffectView()
            blur.material = .popover
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = 21
            blur.layer?.cornerCurve = .continuous
            blur.layer?.masksToBounds = true
            backdrop = blur
        }
        embed(backdrop, in: content)
        embed(host, in: content)
        let workspace = NSWorkspace.shared
        let accessibility = workspace.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .map { _ in workspace.accessibilityDisplayShouldReduceTransparency }
            .prepend(workspace.accessibilityDisplayShouldReduceTransparency)
        glassUpdates = settings.$transparency.combineLatest(accessibility).sink { [weak backdrop] percent, reduced in
            backdrop?.alphaValue = reduced ? 1 : 1 - percent / 100
        }
        panel.contentView = content
        panel.initialFirstResponder = content
        if !panel.setFrameUsingName("ShelfGridLocation") { moveToPointerScreen() }
        if let screen = panel.screen ?? NSScreen.main {
            panel.setFrame(panel.constrainFrameRect(panel.frame, to: screen), display: false)
        }
        panel.setFrameAutosaveName("ShelfGridLocation")
    }

    private func embed(_ child: NSView, in parent: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor), child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            child.topAnchor.constraint(equalTo: parent.topAnchor), child.bottomAnchor.constraint(equalTo: parent.bottomAnchor)
        ])
    }

    private func moveToPointerScreen() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let origin = NSPoint(x: area.maxX - panel.frame.width - 20, y: area.midY - panel.frame.height / 2)
        panel.setFrameOrigin(origin)
    }

    func show(focus: Bool = false) {
        store.refresh()
        browser.refresh()
        guard panel != nil else { return }
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }),
           !screen.visibleFrame.intersects(panel.frame) { moveToPointerScreen() }
        let animate = !panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = animate ? 0 : 1
        panel.orderFrontRegardless()
        if focus { panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(panel.contentView) }
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                panel.animator().alphaValue = 1
            }
        }
    }

    @objc func toggle() {
        guard picker == nil else { return }
        if panel.isVisible { panel.orderOut(nil) } else { show(focus: true) }
    }
    @objc func statusClick() {
        if NSApp.currentEvent?.type == .rightMouseUp, let button = status.button {
            let menu = NSMenu()
            for (title, action) in [("显示或收起  \(ShelfSettings.shortcutLabel)", #selector(toggle)), ("添加文件…", #selector(chooseFiles)),
                                    ("退出文件暂存架", #selector(quit))] {
                let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 4), in: button)
        } else { toggle() }
    }

    @objc func chooseFiles() {
        guard picker == nil else { return }
        let destination = browser.current
        let dialog = NSOpenPanel()
        picker = dialog
        dialog.prompt = "添加"
        dialog.canChooseDirectories = true
        dialog.allowsMultipleSelection = true
        dialog.level = .floating
        dialog.begin { [weak self] response in
            guard let self else { return }
            self.picker = nil
            if response == .OK { self.browser.add(dialog.urls, at: destination) }
            self.show()
        }
        dialog.makeKeyAndOrderFront(nil)
    }

    @objc func quit() { NSApp.terminate(nil) }
    @objc func addToShelf(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        if !browser.receive(pboard, into: nil) { error.pointee = "未找到可读取的本地文件。" }
        show()
    }

    func application(_ application: NSApplication, open urls: [URL]) { browser.add(urls, to: nil); show() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { show(); return true }
}

@main
struct GlassShelfMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = ShelfApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
