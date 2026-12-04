import AppKit
import WireproxyCore

/// Значок в строке меню и его меню (contracts/ui.md). Показывает модель меню и
/// передаёт команды; собственной логики управления процессом здесь нет.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    struct Actions {
        var start: () -> Void
        var stop: () -> Void
        var restart: () -> Void
        var checkNow: () -> Void
        var viewLogs: () -> Void
        var settings: () -> Void
        var quit: () -> Void
        /// Меню открыто и закрыто: показатели процесса собираются только между ними (FR-030, FR-031).
        var menuOpened: () -> Void
        var menuClosed: () -> Void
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
        items.menu.delegate = self
    }

    func menuWillOpen(_ menu: NSMenu) { actions.menuOpened() }

    func menuDidClose(_ menu: NSMenu) { actions.menuClosed() }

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
        showMetrics(model.metricsLine, in: items)
        items.start.isEnabled = model.commands.start
        items.stop.isEnabled = model.commands.stop
        items.restart.isEnabled = model.commands.restart
        items.checkNow.isEnabled = model.commands.checkNow
        items.viewLogs.isEnabled = model.commands.viewLogs
        items.settings.isEnabled = model.commands.settings
        items.quit.isEnabled = model.commands.quit
    }

    /// Строка показателей: значки SF Symbols и значения с единицами в одну
    /// строку (contracts/ui.md). Символы монохромные, системного цвета и одного
    /// размера; цифры одинаковой ширины, чтобы значения не прыгали при
    /// обновлении. Для VoiceOver — текстовая подпись целиком.
    private func showMetrics(_ line: MenuModel.MetricsLine?, in items: MenuItems) {
        items.metricsStart.isHidden = line == nil
        items.metrics.isHidden = line == nil
        guard let line else { return }
        items.metrics.attributedTitle = Self.metricsTitle(line)
        items.metrics.setAccessibilityLabel(line.accessibilityLabel)
    }

    static func metricsTitle(_ line: MenuModel.MetricsLine) -> NSAttributedString {
        let size = NSFont.menuFont(ofSize: 0).pointSize
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        let color = NSColor.secondaryLabelColor
        let symbols = NSImage.SymbolConfiguration(pointSize: size, weight: .regular).applying(.init(paletteColors: [color]))
        let text: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let title = NSMutableAttributedString()
        for (index, part) in [("cpu", "CPU", line.cpu), ("memorychip", "Memory", line.memory), ("clock", "Uptime", line.uptime)].enumerated() {
            if index > 0 { title.append(NSAttributedString(string: "   ", attributes: text)) }
            if let image = NSImage(systemSymbolName: part.0, accessibilityDescription: part.1)?.withSymbolConfiguration(symbols) {
                let attachment = NSTextAttachment()
                attachment.image = image
                // Значок по центру строчных букв.
                attachment.bounds = CGRect(
                    x: 0, y: (font.capHeight - image.size.height) / 2, width: image.size.width, height: image.size.height)
                title.append(NSAttributedString(attachment: attachment))
            }
            title.append(NSAttributedString(string: " " + part.2, attributes: text))
        }
        return title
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
