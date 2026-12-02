import AppKit

/// Пункты меню значка (contracts/ui.md, «Меню»). В истории 1 — состояние
/// процесса, ошибка операции и команды Start, Stop, Restart, Settings…, Quit.
@MainActor
struct MenuItems {
    let menu: NSMenu
    /// Строки состояния — неактивные пункты.
    let status: NSMenuItem
    let notice: NSMenuItem
    let hint: NSMenuItem
    let start: NSMenuItem
    let stop: NSMenuItem
    let restart: NSMenuItem
    let settings: NSMenuItem
    let quit: NSMenuItem
}

@MainActor
enum MenuBuilder {
    /// Собирает меню; команды отправляются объекту `target`.
    static func build(
        target: AnyObject, start: Selector, stop: Selector, restart: Selector, settings: Selector, quit: Selector
    ) -> MenuItems {
        let menu = NSMenu()
        // Доступность команд задаёт модель меню, а не автоматическая проверка AppKit.
        menu.autoenablesItems = false

        func line() -> NSMenuItem {
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            item.isEnabled = false
            return item
        }
        func command(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target
            return item
        }

        let items = MenuItems(
            menu: menu, status: line(), notice: line(), hint: line(),
            start: command("Start", start), stop: command("Stop", stop), restart: command("Restart", restart),
            settings: command("Settings…", settings, key: ","), quit: command("Quit", quit, key: "q"))
        for item in [
            items.status, items.notice, items.hint, .separator(), items.start, items.stop, items.restart, .separator(),
            items.settings, .separator(), items.quit,
        ] {
            menu.addItem(item)
        }
        return items
    }
}
