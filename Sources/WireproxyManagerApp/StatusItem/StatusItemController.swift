import AppKit
import WireproxyCore

/// Значок в строке меню и его меню (contracts/ui.md). Показывает модель меню и
/// передаёт команды; собственной логики управления процессом здесь нет.
@MainActor
final class StatusItemController: NSObject {
    struct Actions {
        var start: () -> Void
        var stop: () -> Void
        var restart: () -> Void
        var checkNow: () -> Void
        var viewLogs: () -> Void
        var settings: () -> Void
        var quit: () -> Void
    }

    private let item: NSStatusItem
    private let actions: Actions
    private var items: MenuItems?
    /// Строки прокси в меню: строка и, если есть, пояснение под ней — на каждый прокси.
    private var proxyItems: [NSMenuItem] = []

    init(actions: Actions) {
        self.actions = actions
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        let items = MenuBuilder.build(
            target: self, start: #selector(start), stop: #selector(stop), restart: #selector(restart),
            checkNow: #selector(checkNow), viewLogs: #selector(viewLogs), settings: #selector(settings), quit: #selector(quit))
        item.menu = items.menu
        self.items = items
    }

    var menu: NSMenu? { items?.menu }

    /// Показывает состояние: значок по `IconState`, строки состояния, доступность команд.
    func apply(_ model: MenuModel) {
        guard let items else { return }
        // Символ и описание для VoiceOver — из contracts/ui.md.
        let image = NSImage(systemSymbolName: model.icon.symbolName, accessibilityDescription: model.icon.accessibilityDescription)
        item.button?.image = image
        item.button?.setAccessibilityLabel(model.icon.accessibilityDescription)

        items.status.title = model.statusLine
        items.notice.title = model.noticeLine ?? ""
        items.notice.isHidden = model.noticeLine == nil
        items.hint.title = model.hintLine ?? ""
        items.hint.isHidden = model.hintLine == nil
        showProxyLines(model.proxyLines, in: items)
        items.start.isEnabled = model.commands.start
        items.stop.isEnabled = model.commands.stop
        items.restart.isEnabled = model.commands.restart
        items.checkNow.isEnabled = model.commands.checkNow
        items.viewLogs.isEnabled = model.commands.viewLogs
        items.settings.isEnabled = model.commands.settings
        items.quit.isEnabled = model.commands.quit
    }

    /// Заменяет строки прокси: прежние убираются, новые встают после разделителя.
    private func showProxyLines(_ lines: [MenuModel.ProxyLine], in items: MenuItems) {
        let previous = proxyItems
        proxyItems = lines.flatMap { line -> [NSMenuItem] in
            // Строки состояния — неактивные пункты; пояснение — с отступом под своей строкой.
            let title = NSMenuItem(title: line.text, action: nil, keyEquivalent: "")
            title.isEnabled = false
            guard let detail = line.detail else { return [title] }
            let note = NSMenuItem(title: detail, action: nil, keyEquivalent: "")
            note.isEnabled = false
            note.indentationLevel = 1
            return [title, note]
        }
        var all = items.menu.items.filter { item in !previous.contains { $0 === item } }
        let start = (all.firstIndex { $0 === items.proxiesStart } ?? all.count - 1) + 1
        all.insert(contentsOf: proxyItems, at: start)
        items.menu.items = all
    }

    @objc private func start() { actions.start() }
    @objc private func stop() { actions.stop() }
    @objc private func restart() { actions.restart() }
    @objc private func checkNow() { actions.checkNow() }
    @objc private func viewLogs() { actions.viewLogs() }
    @objc private func settings() { actions.settings() }
    @objc private func quit() { actions.quit() }
}
