import ServiceManagement
import SwiftUI

@MainActor
final class ShelfSettings: ObservableObject {
    static let shortcutLabel = "⌘⌥T"
    static let transparencyKey = "shelf.glassTransparency"
    private let defaults: UserDefaults
    private let loginService = SMAppService.mainApp
    private let configuredLoginKey = "shelf.configuredLogin"

    @Published var transparency: Double {
        didSet { defaults.set(transparency, forKey: Self.transparencyKey) }
    }
    @Published private(set) var loginStatus: SMAppService.Status = .notRegistered
    @Published private(set) var loginError: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.object(forKey: Self.transparencyKey) as? Double ?? 10
        transparency = min(100, max(0, saved))
    }

    func configureLoginOnFirstLaunch() {
        refreshLogin()
        guard !defaults.bool(forKey: configuredLoginKey) else { return }
        switch loginStatus {
        case .notRegistered, .notFound:
            setLoginEnabled(true)
        case .enabled, .requiresApproval:
            defaults.set(true, forKey: configuredLoginKey)
        @unknown default:
            break
        }
    }

    func refreshLogin() { loginStatus = loginService.status }

    func setLoginEnabled(_ enabled: Bool) {
        loginError = nil
        do {
            if enabled { try loginService.register() }
            else { try loginService.unregister() }
            defaults.set(true, forKey: configuredLoginKey)
        } catch {
            loginError = error.localizedDescription
        }
        refreshLogin()
    }
}

struct ShelfSettingsView: View {
    @ObservedObject var settings: ShelfSettings
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("设置").font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("玻璃透明度")
                    Spacer()
                    Text("\(Int(settings.transparency.rounded()))%").monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: $settings.transparency, in: 0...100, step: 1) { Text("玻璃透明度") }
                    .labelsHidden().disabled(reduceTransparency)
                    .accessibilityValue("\(Int(settings.transparency.rounded()))%")
                if reduceTransparency {
                    Text("系统已开启「减少透明度」").font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            Toggle("登录后自动启动", isOn: Binding(
                get: { settings.loginStatus == .enabled || settings.loginStatus == .requiresApproval },
                set: { settings.setLoginEnabled($0) }
            )).toggleStyle(.switch).controlSize(.small)
            if settings.loginStatus == .requiresApproval {
                Text("等待在系统设置中允许").font(.caption).foregroundStyle(.secondary)
                Button("打开登录项设置") { SMAppService.openSystemSettingsLoginItems() }
            }
            if let error = settings.loginError {
                Text("登录项设置失败：\(error)").font(.caption).foregroundStyle(.secondary)
            } else if settings.loginStatus == .notFound {
                Text("系统找不到已安装的应用").font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("全局快捷键", value: ShelfSettings.shortcutLabel)
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(16).frame(width: 268)
        .onAppear { settings.refreshLogin() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)) { _ in
            settings.refreshLogin()
        }
    }
}
