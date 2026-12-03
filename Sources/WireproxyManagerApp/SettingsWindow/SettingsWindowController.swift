import AppKit
import WireproxyCore

/// Окно настроек: выбор исполняемого файла и конфигурации (FR-004), адрес
/// проверки соединения (FR-043, FR-044). Значка в Dock при открытом окне нет:
/// политика активации приложения не меняется (FR-002).
@MainActor
package final class SettingsWindowController: NSWindowController {
    private let store: any SettingsStore
    private let onChange: () -> Void
    private var view: SettingsView?

    /// `onChange` вызывается после сохранения изменённых настроек.
    package init(store: any SettingsStore, onChange: @escaping () -> Void) {
        self.store = store
        self.onChange = onChange
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 170), styleMask: [.titled, .closable],
            backing: .buffered, defer: true)
        window.title = "Wireproxy Manager Settings"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let view = SettingsView(
            target: self, chooseBinary: #selector(chooseBinary), chooseConfiguration: #selector(chooseConfiguration),
            commitCheckURL: #selector(commitCheckURL), restoreDefaultCheckURL: #selector(restoreDefaultCheckURL))
        window.contentView = view
        self.view = view
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show() {
        refresh()
        window?.center()
        NSApplication.shared.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func refresh() {
        let settings = Settings.load(from: store)
        view?.binary.show(settings.binaryPath)
        view?.configuration.show(settings.configPath)
        view?.checkURL.stringValue = settings.checkURL.absoluteString
        view?.checkURLMessage.stringValue = ""
    }

    /// Адрес проверки введён. Некорректный адрес отклоняется с сообщением:
    /// прежнее значение остаётся действующим (FR-044).
    @objc private func commitCheckURL() {
        guard let view else { return }
        var settings = Settings.load(from: store)
        let text = view.checkURL.stringValue
        guard text != settings.checkURL.absoluteString else {
            view.checkURLMessage.stringValue = ""
            return
        }
        guard settings.setCheckURL(text) else {
            view.checkURLMessage.stringValue = Settings.checkURLRefusedMessage
            return
        }
        settings.save(to: store)
        refresh()
        onChange()
    }

    /// Возврат адреса проверки по умолчанию (FR-043).
    @objc private func restoreDefaultCheckURL() {
        var settings = Settings.load(from: store)
        settings.restoreDefaultCheckURL()
        settings.save(to: store)
        refresh()
        onChange()
    }

    @objc private func chooseBinary() {
        choose(current: Settings.load(from: store).binaryPath) { $0.binaryPath = $1 }
    }

    @objc private func chooseConfiguration() {
        choose(current: Settings.load(from: store).configPath) { $0.configPath = $1 }
    }

    /// Выбор файла: приложение запоминает только путь и файл не открывает.
    private func choose(current: String?, _ assign: (inout Settings, String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.showsHiddenFiles = true
        if let current { panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent() }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var settings = Settings.load(from: store)
        assign(&settings, url.path)
        settings.save(to: store)
        refresh()
        onChange()
    }
}
