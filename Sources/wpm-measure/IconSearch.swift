import Foundation

/// Поиск значка строки меню в дереве средств доступности (R-12). К системе
/// не обращается: дерево задаётся замыканиями, поэтому правила поиска
/// проверяются без разрешения средств доступности.
public enum IconSearch {
    /// Описания значка для средств доступности — тексты из contracts/ui.md.
    public static let knownDescriptions: Set<String> = [
        "Wireproxy stopped",
        "Wireproxy running, checking connection",
        "Wireproxy running, connection available",
        "Wireproxy running, connection unavailable",
        "Wireproxy running, connection check unavailable",
        "Wireproxy failed",
    ]
    /// Роль элемента значка.
    public static let buttonRole = "AXButton"
    /// Процесс, который на macOS 27 размещает значки строки меню.
    public static let hostBundleIdentifier = "com.apple.MenuBarAgent"
    /// Предел глубины обхода: дочерние элементы процесса-владельца строки
    /// меню — глубина 1. Наблюдаемая глубина значка — 3.
    public static let depthLimit = 4
    /// Предел числа просмотренных элементов за один опрос.
    public static let nodeLimit = 256

    /// Роль пункта меню.
    public static let menuItemRole = "AXMenuItem"

    /// Что средства доступности сообщили об элементе открытого меню значка.
    public struct MenuEntry: Equatable, Sendable {
        public var owner: Int32
        public var role: String
        public var title: String
        public var isEnabled: Bool

        public init(owner: Int32, role: String, title: String, isEnabled: Bool) {
            self.owner = owner
            self.role = role
            self.title = title
            self.isEnabled = isEnabled
        }
    }

    /// Итог поиска пункта меню по названию.
    public enum MenuChoice: Equatable, Sendable {
        /// Номер пункта в переданном списке.
        case item(Int)
        /// Пункт есть, но недоступен: нажатие ничего бы не сделало.
        case disabled
        case absent
    }

    /// Пункт меню приложения с точно таким названием.
    public static func menuItem(titled title: String, ownedBy pid: Int32, among entries: [MenuEntry]) -> MenuChoice {
        let index = entries.firstIndex { $0.owner == pid && $0.role == menuItemRole && $0.title == title }
        guard let index else { return .absent }
        return entries[index].isEnabled ? .item(index) : .disabled
    }

    /// Названия пунктов меню приложения сверху вниз; пункты без названия — разделители — пропускаются.
    public static func menuLines(ownedBy pid: Int32, among entries: [MenuEntry]) -> [String] {
        entries.filter { $0.owner == pid && $0.role == menuItemRole && !$0.title.isEmpty }.map(\.title)
    }

    /// Что средства доступности ответили на запрос элемента в точке окна меню.
    public enum Probe<Element> {
        case element(Element)
        /// Элемента в точке нет — достоверный ответ.
        case nothing
        /// Запрос не выполнен: что в точке, неизвестно.
        case failed
    }

    /// Пункты открытого меню по точкам внутри его окон, сверху вниз; `failed`
    /// — хотя бы один запрос не выполнен, и список может быть неполон.
    /// `owner`, `role`, `title` и `isEnabled` возвращают `nil`, если запрос не
    /// выполнен; отсутствие атрибута у элемента — не ошибка. Опрашиваются только
    /// точки на активных дисплеях `screens`: окно, появляющееся вместе с меню,
    /// может выходить за край экрана, и поиск элемента там отвечает отказом,
    /// хотя пункта меню там быть не может. `screens == nil` — список дисплеев не
    /// получен: какие точки на экране, неизвестно, и просмотр ошибочен.
    public static func menuScan<Element>(
        windows: [CGRect], screens: [CGRect]?, step: CGFloat, ownedBy pid: Int32, probe: (CGFloat, CGFloat) -> Probe<Element>,
        owner: (Element) -> Int32?, same: (Element, Element) -> Bool, role: (Element) -> String?, title: (Element) -> String?,
        isEnabled: (Element) -> Bool?
    ) -> (entries: [MenuEntry], elements: [Element], failed: Bool) {
        var entries: [MenuEntry] = []
        var elements: [Element] = []
        guard let screens else { return ([], [], true) }
        var failed = false
        for window in windows {
            var y = window.minY + step / 2
            while y < window.maxY {
                let point = CGPoint(x: window.midX, y: y)
                y += step
                guard screens.contains(where: { $0.contains(point) }) else { continue }
                let found = probe(point.x, point.y)
                if case .failed = found { failed = true }
                guard case .element(let hit) = found else { continue }
                // Владелец не прочитан: строка не чужая, а неизвестная.
                guard let hitOwner = owner(hit) else {
                    failed = true
                    continue
                }
                guard hitOwner == pid, !elements.contains(where: { same($0, hit) }) else { continue }
                let hitRole = role(hit)
                let hitTitle = title(hit)
                let hitEnabled = isEnabled(hit)
                if hitRole == nil || hitTitle == nil || hitEnabled == nil { failed = true }
                elements.append(hit)
                entries.append(MenuEntry(owner: pid, role: hitRole ?? "", title: hitTitle ?? "", isEnabled: hitEnabled ?? false))
            }
        }
        return (entries, elements, failed)
    }

    /// Итог чтения значка.
    public enum Reading: Equatable, Sendable {
        case description(String)
        /// Описание прочитать нельзя: причина — текст для результата.
        case notReadable(String)
    }

    /// Итог прежнего способа — атрибута `AXExtrasMenuBar` самого приложения.
    public enum ExtrasLookup: Equatable, Sendable {
        case description(String)
        /// Доступа нет либо процесс недоступен: второй способ не поможет.
        case refused(String)
        /// У приложения значок не найден; причина — на случай, если его не найдёт и второй способ.
        case empty(String)
    }

    /// Порядок чтения: сначала прежний способ, затем дерево процесса,
    /// размещающего строку меню.
    public static func reading(extras: ExtrasLookup, hosted: () -> String?) -> Reading {
        switch extras {
        case .description(let text): .description(text)
        case .refused(let reason): .notReadable(reason)
        case .empty(let reason): hosted().map(Reading.description) ?? .notReadable(reason)
        }
    }

    /// Значок процесса `pid` в дереве процесса `host` и его описание: первая в
    /// обходе в глубину кнопка этого процесса с описанием одного из известных
    /// состояний. Место значка в дереве не задаётся: порядок значков в строке
    /// меню меняется. Каждое обращение к замыканию у настоящего дерева —
    /// запрос к другому процессу, поэтому обход ограничен по глубине и числу
    /// элементов, а поддеревья посторонних процессов не просматриваются.
    public static func statusItem<Element>(
        ownedBy pid: Int32, host: Int32, under roots: [Element],
        owner: (Element) -> Int32, role: (Element) -> String, description: (Element) -> String,
        children: (Element) -> [Element]
    ) -> (element: Element, description: String)? {
        var visited = 0
        func visit(_ element: Element, depth: Int) -> (element: Element, description: String)? {
            guard visited < nodeLimit else { return nil }
            visited += 1
            let elementOwner = owner(element)
            if elementOwner == pid, role(element) == buttonRole {
                let text = description(element)
                if knownDescriptions.contains(text) { return (element, text) }
            }
            guard depth < depthLimit, elementOwner == pid || elementOwner == host else { return nil }
            for child in children(element) {
                if let found = visit(child, depth: depth + 1) { return found }
            }
            return nil
        }
        for root in roots {
            if let found = visit(root, depth: 1) { return found }
        }
        return nil
    }

    /// То же, только описание.
    public static func statusItemDescription<Element>(
        ownedBy pid: Int32, host: Int32, under roots: [Element],
        owner: (Element) -> Int32, role: (Element) -> String, description: (Element) -> String,
        children: (Element) -> [Element]
    ) -> String? {
        statusItem(ownedBy: pid, host: host, under: roots, owner: owner, role: role, description: description, children: children)?
            .description
    }
}
