import AppKit
import ApplicationServices
import Foundation

/// Чтение значка приложения в строке меню по описанию для средств
/// доступности (R-12) — тому же тексту, что в contracts/ui.md.
///
///   wpm-measure icon --pid <PID>
///   wpm-measure icon --pid <PID> --wait <описание> [--timeout <секунды>]
///   wpm-measure icon --pid <PID> --press <пункт меню> [--expect <описание>] [--wait …]
///   wpm-measure icon --pid <PID> --menu
///
/// `--press` открывает меню значка и нажимает пункт с точно таким названием —
/// так же, как это делает щелчок; с `--expect` нажатия нет, если значок перед
/// ним показывает другое состояние. Отсчёт `--wait` тогда начинается перед
/// нажатием. `--menu` печатает названия пунктов меню и закрывает его. Оба
/// параметра нужны замеру срока показа результата ручной проверки (SC-004).
///
/// Разрешение средств доступности нужно программе, которая запускает утилиту,
/// — обычно программе терминала; самому приложению оно не нужно. Если
/// описание прочитать нельзя, утилита сообщает причину и завершается с кодом
/// 3: тогда применяется запасной способ R-12.
///
/// Значок ищется двумя способами по порядку (правила — в `IconSearch`):
/// сначала у самого приложения, в атрибуте `AXExtrasMenuBar`; если там его
/// нет — в дереве процесса, размещающего строку меню. На macOS 27.2.1
/// работает только второй: значки рисует `MenuBarAgent`, а элемент значка,
/// принадлежащий приложению, доступен через его дерево. Поиск повторяется
/// при каждом опросе; найденный элемент между опросами не сохраняется.
package enum IconWatch {
    static let usage =
        "wpm-measure icon --pid <PID> [--press <menu item> [--expect <description>]] [--wait <description> [--timeout <seconds>]]\n"
        + "       wpm-measure icon --pid <PID> --menu"
    /// Сколько ждать появления пунктов меню после нажатия на значок.
    static let menuTimeout = 3.0
    /// Шаг точек по высоте окна меню: меньше высоты самого низкого пункта.
    static let menuProbeStep: CGFloat = 6
    /// Сколько ждать нужного состояния, если срок не задан.
    static let defaultTimeout = 90.0
    /// Шаг опроса при ожидании.
    static let pollInterval: UInt32 = 50_000
    /// Сколько ждать ответа другого процесса на один запрос средств
    /// доступности: не ответивший процесс не должен останавливать опрос.
    static let messagingTimeout: Float = 1

    static func text(_ element: AXUIElement, _ attribute: String) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return "" }
        return value as? String ?? ""
    }

    static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    /// Описание значка строки меню процесса.
    static func read(pid: Int32) -> IconSearch.Reading {
        IconSearch.reading(extras: extras(pid: pid)) { hosted(pid: pid) }
    }

    /// Прежний способ: значок — первый элемент `AXExtrasMenuBar` приложения.
    static func extras(pid: Int32) -> IconSearch.ExtrasLookup {
        let application = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(application, "AXExtrasMenuBar" as CFString, &value)
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            switch status {
            case .apiDisabled: return .refused("accessibility access is not granted to the launching program")
            case .invalidUIElement, .cannotComplete: return .refused("the process is not available to accessibility")
            default: return .empty("the process has no status item")
            }
        }
        // swift-format-ignore: NeverForceUnwrap
        guard let item = children(value as! AXUIElement).first else { return .empty("the process has no status item") }
        for attribute in [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute] {
            let found = text(item, attribute)
            if !found.isEmpty { return .description(found) }
        }
        return .empty("the status item has no accessibility description")
    }

    static func owner(_ element: AXUIElement) -> Int32 {
        ownerIfRead(element) ?? 0
    }

    /// Процесс-владелец элемента; `nil` — запрос не выполнен.
    static func ownerIfRead(_ element: AXUIElement) -> Int32? {
        var owner: pid_t = 0
        return AXUIElementGetPid(element, &owner) == .success ? owner : nil
    }

    /// Способ для macOS 27: кнопка приложения в дереве процесса, размещающего
    /// строку меню.
    static func hostedItem(pid: Int32) -> (element: AXUIElement, description: String)? {
        let hosts = NSRunningApplication.runningApplications(withBundleIdentifier: IconSearch.hostBundleIdentifier)
        guard let host = hosts.first?.processIdentifier else { return nil }
        return IconSearch.statusItem(
            ownedBy: pid, host: host, under: children(AXUIElementCreateApplication(host)),
            owner: { owner($0) }, role: { text($0, kAXRoleAttribute) }, description: { text($0, kAXDescriptionAttribute) },
            children: { children($0) })
    }

    static func hosted(pid: Int32) -> String? {
        hostedItem(pid: pid)?.description
    }

    // MARK: - Меню значка

    /// Открытое меню значка: сведения о пунктах сверху вниз и сами элементы.
    struct OpenMenu {
        var button: AXUIElement
        var entries: [IconSearch.MenuEntry] = []
        var elements: [AXUIElement] = []
        /// Окна процесса, бывшие до открытия меню: окна меню — остальные.
        var known: Set<Int> = []
        /// Хотя бы один запрос при просмотре не выполнен: пункты могут быть неполны.
        var failed = false
    }

    static func uptime() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
    }

    /// Окна процесса: номер и границы. Разрешений список окон не требует.
    static func windows(of pid: Int32) -> [(number: Int, bounds: CGRect)] {
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard window[kCGWindowOwnerPID as String] as? Int32 == pid, let number = window[kCGWindowNumber as String] as? Int,
                let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) })
            else { return nil }
            return (number, bounds)
        }
    }

    /// Нажатие в фоне: пока меню открыто, приложение на этот вызов не
    /// отвечает, и он заканчивается только по сроку ожидания.
    static func pressInBackground(_ element: AXUIElement) {
        // Ссылка на элемент неизменяема; обращение к нему — отдельный запрос к другому процессу.
        nonisolated(unsafe) let target = element
        DispatchQueue.global().async { _ = AXUIElementPerformAction(target, kAXPressAction as CFString) }
    }

    /// Открывает меню значка. Пункты меню в дереве приложения не видны,
    /// поэтому берутся по точкам внутри окон, появившихся после нажатия.
    static func openMenu(pid: Int32) -> OpenMenu? {
        guard let button = hostedItem(pid: pid)?.element else { return nil }
        let known = Set(windows(of: pid).map(\.number))
        pressInBackground(button)
        let systemWide = AXUIElementCreateSystemWide()
        let deadline = uptime() + menuTimeout
        var menu = OpenMenu(button: button, known: known)
        // Меню считается открытым, когда два просмотра подряд дали одни и те
        // же пункты: первый может прийтись на время его появления.
        var previous: [IconSearch.MenuEntry] = []
        repeat {
            usleep(pollInterval)
            previous = menu.entries
            menu = scan(button: button, known: known, pid: pid, systemWide: systemWide)
            if !menu.failed, !IconSearch.menuLines(ownedBy: pid, among: menu.entries).isEmpty, menu.entries == previous { return menu }
        } while uptime() < deadline
        // Пунктов нет: меню могло открыться, поэтому закрывается.
        close(menu)
        return nil
    }

    /// Границы активных дисплеев в координатах окон; `nil` — список не получен.
    static func displays() -> [CGRect]? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var list = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &list, &count) == .success, count > 0 else { return nil }
        return list.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    /// Атрибут-строка; `nil` — запрос не выполнен. Отсутствие атрибута — пустая строка.
    static func attribute(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
        case .success: return value as? String ?? ""
        case .noValue, .attributeUnsupported: return ""
        default: return nil
        }
    }

    /// Пункты открытого меню: по точкам внутри окон, появившихся после нажатия.
    /// Пункт причины появляется и исчезает вместе с ней, поэтому пункты
    /// находятся заново при каждом просмотре.
    static func scan(button: AXUIElement, known: Set<Int>, pid: Int32, systemWide: AXUIElement = AXUIElementCreateSystemWide()) -> OpenMenu {
        let found = IconSearch.menuScan(
            windows: windows(of: pid).filter { !known.contains($0.number) }.map(\.bounds), screens: displays(), step: menuProbeStep,
            ownedBy: pid,
            probe: { x, y in
                var hit: AXUIElement?
                let status = AXUIElementCopyElementAtPosition(systemWide, Float(x), Float(y), &hit)
                if status == .success, let hit { return .element(hit) }
                return status == .noValue ? .nothing : .failed
            },
            owner: { ownerIfRead($0) }, same: { CFEqual($0, $1) }, role: { attribute($0, kAXRoleAttribute) },
            title: { attribute($0, kAXTitleAttribute) },
            isEnabled: { element in
                var enabled: CFTypeRef?
                switch AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabled) {
                case .success: return enabled as? Bool ?? false
                case .noValue, .attributeUnsupported: return false
                default: return nil
                }
            })
        return OpenMenu(button: button, entries: found.entries, elements: found.elements, known: known, failed: found.failed)
    }

    /// Закрывает меню без выбора пункта.
    static func close(_ menu: OpenMenu) {
        for element in menu.elements {
            var parent: CFTypeRef?
            let candidates = [element] + (AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent) == .success ? [parent] : [])
            for candidate in candidates {
                // swift-format-ignore: NeverForceUnwrap
                guard let candidate, CFGetTypeID(candidate) == AXUIElementGetTypeID(), text(candidate as! AXUIElement, kAXRoleAttribute) == "AXMenu"
                else { continue }
                // swift-format-ignore: NeverForceUnwrap
                if AXUIElementPerformAction(candidate as! AXUIElement, kAXCancelAction as CFString) == .success { return }
            }
        }
        // Запасной путь: повторное нажатие на значок закрывает меню.
        pressInBackground(menu.button)
        usleep(pollInterval)
    }

    /// `--menu`: названия пунктов меню.
    static func printMenu(pid: Int32) -> Int32 {
        if case .notReadable(let reason) = read(pid: pid) { return notReadable(reason) }
        guard let menu = openMenu(pid: pid) else { return notReadable("the menu of the status item did not open") }
        for line in IconSearch.menuLines(ownedBy: pid, among: menu.entries) { print("menu_item=\(line)") }
        close(menu)
        print("result=read")
        return 0
    }

    static func notReadable(_ reason: String) -> Int32 {
        print("result=not_readable")
        print("reason=\(reason)")
        return 3
    }

    /// `--press`: нажимает пункт меню. Возвращает момент перед нажатием либо код завершения.
    /// Момент — в секундах и, без округления, в наносекундах монотонных часов.
    static func press(_ title: String, expecting expected: String?, pid: Int32) -> Result<(seconds: Double, nanoseconds: UInt64), PressFailure> {
        if case .notReadable(let reason) = read(pid: pid) { return .failure(PressFailure(code: notReadable(reason))) }
        guard let menu = openMenu(pid: pid) else {
            return .failure(PressFailure(code: notReadable("the menu of the status item did not open")))
        }
        let index: Int
        switch IconSearch.menuItem(titled: title, ownedBy: pid, among: menu.entries) {
        case .item(let found): index = found
        case .disabled:
            close(menu)
            return .failure(PressFailure(code: notReadable("the menu item is disabled: \(title)")))
        case .absent:
            close(menu)
            return .failure(PressFailure(code: notReadable("the menu has no such item: \(title)")))
        }
        // Состояние значка — непосредственно перед нажатием.
        guard case .description(let before) = read(pid: pid) else {
            close(menu)
            return .failure(PressFailure(code: notReadable("the status item is not readable while its menu is open")))
        }
        print("icon_before=\(before)")
        if let expected, before != expected {
            close(menu)
            print("result=unexpected_icon")
            print("reason=the icon was expected to be: \(expected)")
            return .failure(PressFailure(code: 2))
        }
        let startedNanoseconds = DispatchTime.now().uptimeNanoseconds
        let started = Double(startedNanoseconds) / 1_000_000_000
        // Отметка нажатия в наносекундах — для вердикта без округления (P1.8).
        print("press_started_ns=\(startedNanoseconds)")
        let status = AXUIElementPerformAction(menu.elements[index], kAXPressAction as CFString)
        guard status == .success else {
            close(menu)
            return .failure(PressFailure(code: notReadable("the menu item was not pressed: AXError \(status.rawValue)")))
        }
        print("pressed=\(title)")
        print(String(format: "press_call_s=%.3f", uptime() - started))
        return .success((started, startedNanoseconds))
    }

    package struct PressFailure: Error, Equatable {
        package var code: Int32

        package init(code: Int32) {
            self.code = code
        }
    }

    /// Выполняет подкоманду; `nil` — аргументы неверны.
    static func run(_ arguments: [String]) -> Int32? {
        guard let pid = value(of: "--pid", in: arguments).flatMap({ Int32($0) }), pid > 0 else { return nil }
        let wanted = value(of: "--wait", in: arguments)
        var timeout = defaultTimeout
        if let text = value(of: "--timeout", in: arguments) {
            guard let seconds = Double(text), seconds > 0 else { return nil }
            timeout = seconds
        }
        let pressed = value(of: "--press", in: arguments)
        let expected = value(of: "--expect", in: arguments)
        let listsMenu = arguments.contains("--menu")
        // Параметр без значения, `--expect` без `--press`, `--menu` вместе с другим действием — ошибка.
        for (option, parsed) in [("--press", pressed), ("--expect", expected), ("--wait", wanted)] where arguments.contains(option) {
            guard parsed != nil else { return nil }
        }
        guard expected == nil || pressed != nil, !listsMenu || (pressed == nil && wanted == nil) else { return nil }

        print("pid=\(pid)")
        print("accessibility_trusted=\(AXIsProcessTrusted())")
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), messagingTimeout)
        if listsMenu { return printMenu(pid: pid) }
        var started = uptime()
        if let pressed {
            switch press(pressed, expecting: expected, pid: pid) {
            case .success(let moment): started = moment.seconds
            case .failure(let failure): return failure.code
            }
        }
        var last = ""
        // Наибольшая длительность одного чтения: ею ограничена точность замера.
        var slowestRead = 0.0
        while true {
            let readStarted = uptime()
            let reading = read(pid: pid)
            slowestRead = max(slowestRead, uptime() - readStarted)
            switch reading {
            case .notReadable(let reason):
                return notReadable(reason)
            case .description(let text):
                last = text
            }
            let waited = uptime() - started
            guard let wanted else {
                print("icon_description=\(last)")
                print(String(format: "max_read_s=%.3f", slowestRead))
                print("result=read")
                return 0
            }
            if last == wanted || waited >= timeout {
                print("icon_description=\(last)")
                print("wait_for=\(wanted)")
                print(String(format: "waited_s=%.3f", waited))
                print(String(format: "max_read_s=%.3f", slowestRead))
                print("result=\(last == wanted ? "reached" : "timeout")")
                return last == wanted ? 0 : 1
            }
            usleep(pollInterval)
        }
    }
}
