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
        var settings: () -> Void
        var quit: () -> Void
    }

    private let item: NSStatusItem
    private let actions: Actions
    private var items: MenuItems?

    init(actions: Actions) {
        self.actions = actions
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        let items = MenuBuilder.build(
            target: self, start: #selector(start), stop: #selector(stop), restart: #selector(restart),
            settings: #selector(settings), quit: #selector(quit))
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
        items.start.isEnabled = model.commands.start
        items.stop.isEnabled = model.commands.stop
        items.restart.isEnabled = model.commands.restart
        items.settings.isEnabled = model.commands.settings
        items.quit.isEnabled = model.commands.quit
    }

    @objc private func start() { actions.start() }
    @objc private func stop() { actions.stop() }
    @objc private func restart() { actions.restart() }
    @objc private func settings() { actions.settings() }
    @objc private func quit() { actions.quit() }
}
