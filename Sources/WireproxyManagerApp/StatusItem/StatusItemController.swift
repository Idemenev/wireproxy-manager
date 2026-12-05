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
    /// Логотип из ресурсов пакета (`MenuBarIcon.png` и `@2x`), шаблонный: цвет
    /// задаёт строка меню в светлой и тёмной теме. Загружается один раз.
    private lazy var logo: NSImage? = {
        guard let image = NSImage(named: "MenuBarIcon")?.copy() as? NSImage else { return nil }
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        return image
    }()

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
        // Вид значка и описание для VoiceOver — из contracts/ui.md
        // (specs/002-amnezia-icons). Приглушение — прозрачность кнопки (решение
        // владельца по итогу T005); выставляется при каждом показе, поэтому при
        // выходе из `stopped` прозрачность возвращается к 1.
        let image: NSImage? = switch model.icon.glyph {
        case .logo: logo
        case .symbol(let name): NSImage(systemSymbolName: name, accessibilityDescription: model.icon.accessibilityDescription)
        }
        item.button?.image = image
        item.button?.alphaValue = model.icon.isDimmed ? 0.5 : 1
        item.button?.setAccessibilityLabel(model.icon.accessibilityDescription)

        Self.setInformation(model.statusLine, of: items.status)
        Self.setInformation(model.noticeLine ?? "", of: items.notice)
        items.notice.isHidden = model.noticeLine == nil
        Self.setInformation(model.hintLine ?? "", of: items.hint, secondary: true)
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

    /// Информационная строка меню. Пункт неактивен — команды у него нет, — но
    /// текст задан цветом обычного текста (`labelColor`), а пояснения —
    /// `secondaryLabelColor`, а не цветом неактивного пункта: замечание о
    /// низкой контрастности по итогам T143.
    static func setInformation(_ text: String, of item: NSMenuItem, secondary: Bool = false) {
        item.title = text
        item.attributedTitle = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.menuFont(ofSize: 0),
                .foregroundColor: secondary ? NSColor.secondaryLabelColor : NSColor.labelColor,
            ])
    }

    /// Строка показателей: значки SF Symbols и значения с единицами в одну
    /// строку (contracts/ui.md). Символы монохромные, системного цвета и одного
    /// размера; цифры одинаковой ширины, чтобы значения не прыгали при
    /// обновлении. Цвет — `labelColor`, как у других информационных строк. Для
    /// VoiceOver — текстовая подпись целиком.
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
        let color = NSColor.labelColor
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
            Self.setInformation(line.text, of: title)
            guard let detail = line.detail else { return [title] }
            let note = NSMenuItem(title: detail, action: nil, keyEquivalent: "")
            note.isEnabled = false
            Self.setInformation(detail, of: note, secondary: true)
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
