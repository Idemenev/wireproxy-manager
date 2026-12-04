import AppKit

/// Пункты меню значка (contracts/ui.md, «Меню»): состояние процесса, ошибка
/// операции, строки прокси, строка показателей процесса и команды Start,
/// Stop, Restart, Check Now, View Logs, Settings…, Quit.
@MainActor
struct MenuItems {
    let menu: NSMenu
    /// Строки состояния — неактивные пункты.
    let status: NSMenuItem
    let notice: NSMenuItem
    let hint: NSMenuItem
    /// Разделитель, после которого идут строки прокси.
    let proxiesStart: NSMenuItem
    /// Разделитель перед строкой показателей и сама строка: только при работающем процессе.
    let metricsStart: NSMenuItem
    let metrics: NSMenuItem
    let start: NSMenuItem
    let stop: NSMenuItem
    let restart: NSMenuItem
    let checkNow: NSMenuItem
    let viewLogs: NSMenuItem
    let settings: NSMenuItem
    let quit: NSMenuItem
}

@MainActor
enum MenuBuilder {
    /// Собирает меню; команды отправляются объекту `target`.
    static func build(
        target: AnyObject, start: Selector, stop: Selector, restart: Selector, checkNow: Selector, viewLogs: Selector,
        settings: Selector, quit: Selector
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
            menu: menu, status: line(), notice: line(), hint: line(), proxiesStart: .separator(), metricsStart: .separator(),
            metrics: line(),
            start: command("Start", start), stop: command("Stop", stop), restart: command("Restart", restart),
            checkNow: command("Check Now", checkNow), viewLogs: command("View Logs", viewLogs),
            settings: command("Settings…", settings, key: ","),
            quit: command("Quit", quit, key: "q"))
        // Строки прокси вставляются после `proxiesStart` при каждом обновлении меню.
        for item in [
            items.status, items.notice, items.hint, items.proxiesStart, items.metricsStart, items.metrics, .separator(), items.start,
            items.stop, items.restart,
            items.checkNow, .separator(), items.viewLogs, items.settings, .separator(), items.quit,
        ] {
            menu.addItem(item)
        }
        return items
    }
}
