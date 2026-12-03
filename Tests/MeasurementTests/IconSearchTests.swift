import Foundation
import Testing
import WireproxyCore
import wpm_measure

/// Поиск значка строки меню в дереве средств доступности (R-12). На macOS 27
/// значок приложения доступен не через само приложение, а через дерево
/// процесса `MenuBarAgent`: окно → группа → кнопка, принадлежащая приложению.
/// Тесты задают такое дерево значениями и к системе не обращаются.
@Suite struct IconSearchTests {
    static let application: Int32 = 84179
    static let host: Int32 = 646
    static let foreign: Int32 = 19552
    static let stopped = "Wireproxy stopped"

    final class Node {
        let owner: Int32
        let role: String
        let description: String
        let children: [Node]

        init(owner: Int32 = IconSearchTests.host, role: String = "AXGroup", description: String = "", _ children: [Node] = []) {
            self.owner = owner
            self.role = role
            self.description = description
            self.children = children
        }

        static func button(owner: Int32 = IconSearchTests.application, _ description: String) -> Node {
            Node(owner: owner, role: "AXButton", description: description)
        }
    }

    /// Счётчики обращений к дереву: каждое обращение у настоящего дерева —
    /// запрос к другому процессу.
    final class Calls {
        var owner = 0
        var children: [ObjectIdentifier] = []
    }

    static func search(_ roots: [Node], calls: Calls = Calls()) -> String? {
        IconSearch.statusItemDescription(
            ownedBy: application, host: host, under: roots,
            owner: {
                calls.owner += 1
                return $0.owner
            },
            role: { $0.role }, description: { $0.description },
            children: {
                calls.children.append(ObjectIdentifier($0))
                return $0.children
            })
    }

    /// Дерево как в диагностике: окно, в нём группы, значок — в группе `index`.
    static func menuBar(iconGroup index: Int, groups: Int = 5, icon: Node) -> [Node] {
        let items = (0..<groups).map { number in
            Node(number == index ? [icon] : [Node.button(owner: foreign, "Clock")])
        }
        return [Node(role: "AXWindow", items), Node(role: "AXMenuBar")]
    }

    // MARK: - Что считается значком

    @Test(arguments: 0..<5)
    func theButtonOfTheApplicationIsFoundWhereverItStands(index: Int) {
        #expect(Self.search(Self.menuBar(iconGroup: index, icon: .button(Self.stopped))) == Self.stopped)
    }

    @Test func everyStateOfTheIconIsRecognised() {
        // Тексты утилиты — те же, что показывает приложение (contracts/ui.md).
        #expect(IconSearch.knownDescriptions == Set(IconState.allCases.map(\.accessibilityDescription)))
        for state in IconState.allCases {
            let text = state.accessibilityDescription
            #expect(Self.search(Self.menuBar(iconGroup: 2, icon: .button(text))) == text)
        }
    }

    @Test func aButtonOfTheSameProcessWithAnotherDescriptionBeforeTheIconIsSkipped() {
        // Элемент с нужным владельцем и ролью, но посторонним текстом стоит раньше значка.
        let group = Node([.button("Wireproxy Manager"), .button(""), .button(Self.stopped)])
        #expect(Self.search([Node(role: "AXWindow", [Node(), group])]) == Self.stopped)
    }

    @Test func anElementOfTheSameProcessThatEnclosesTheIconIsNotTakenForIt() {
        let wrapper = Node(owner: Self.application, role: "AXButton", description: "Status item", [.button(Self.stopped)])
        #expect(Self.search([Node(role: "AXWindow", [Node([wrapper])])]) == Self.stopped)
    }

    @Test func aButtonOfAnotherProcessWithAKnownDescriptionIsNotTaken() {
        let roots = Self.menuBar(iconGroup: 1, icon: .button(owner: Self.foreign, Self.stopped))
        #expect(Self.search(roots) == nil)
    }

    @Test func anElementOfTheApplicationWithAnotherRoleIsNotTaken() {
        let text = Node(owner: Self.application, role: "AXStaticText", description: Self.stopped)
        #expect(Self.search(Self.menuBar(iconGroup: 1, icon: text)) == nil)
    }

    @Test func anArbitraryTextOfTheApplicationIsNotTaken() {
        #expect(Self.search(Self.menuBar(iconGroup: 1, icon: .button("Wireproxy"))) == nil)
        #expect(Self.search(Self.menuBar(iconGroup: 1, icon: .button("wireproxy stopped"))) == nil)
        #expect(Self.search([]) == nil)
    }

    // MARK: - Границы обхода

    @Test func theIconIsFoundAtTheDepthLimitAndNotBelowIt() {
        func chain(depth: Int) -> [Node] {
            var node = Node.button(Self.stopped)
            for _ in 1..<depth { node = Node([node]) }
            return [node]
        }
        #expect(Self.search(chain(depth: 3)) == Self.stopped)
        #expect(Self.search(chain(depth: IconSearch.depthLimit)) == Self.stopped)
        #expect(Self.search(chain(depth: IconSearch.depthLimit + 1)) == nil)
    }

    @Test func theSubtreeOfAnotherProcessIsNotTraversed() {
        // Дочерние элементы чужой программы не запрашиваются: её ответ мог бы задержать опрос.
        let foreignItem = Node(owner: Self.foreign, role: "AXMenuBarItem", [.button(Self.stopped)])
        let calls = Calls()

        #expect(Self.search([Node(role: "AXWindow", [Node([foreignItem])])], calls: calls) == nil)
        #expect(!calls.children.contains(ObjectIdentifier(foreignItem)))
    }

    @Test func oneReadLooksAtNoMoreElementsThanTheLimit() {
        let wide = Node(role: "AXWindow", (0..<10_000).map { _ in Node([Node.button(owner: Self.foreign, "Clock")]) })
        let calls = Calls()

        #expect(Self.search([wide], calls: calls) == nil)
        #expect(calls.owner <= IconSearch.nodeLimit)
        #expect(calls.children.count <= IconSearch.nodeLimit)
    }

    @Test func theSearchStopsAtTheIcon() {
        let calls = Calls()
        #expect(Self.search(Self.menuBar(iconGroup: 0, groups: 200, icon: .button(Self.stopped)), calls: calls) == Self.stopped)
        // Окно, первая группа, значок.
        #expect(calls.owner == 3)
    }

    @Test func theElementOfTheIconIsReturnedTogetherWithItsDescription() {
        let icon = Node.button(Self.stopped)
        let found = IconSearch.statusItem(
            ownedBy: Self.application, host: Self.host, under: Self.menuBar(iconGroup: 3, icon: icon),
            owner: { $0.owner }, role: { $0.role }, description: { $0.description }, children: { $0.children })

        #expect(found?.element === icon)
        #expect(found?.description == Self.stopped)
    }

    // MARK: - Пункт меню значка

    static func entry(_ title: String, owner: Int32 = application, role: String = "AXMenuItem", enabled: Bool = true)
        -> IconSearch.MenuEntry
    {
        IconSearch.MenuEntry(owner: owner, role: role, title: title, isEnabled: enabled)
    }

    /// Меню как в диагностике: строки состояния недоступны, команды — по состоянию.
    static let menu: [IconSearch.MenuEntry] = [
        entry("", role: "AXMenu"),
        entry("Process: Running", enabled: false),
        entry("", enabled: false),
        entry("SOCKS5 127.0.0.1:1080  Available · 21:18", enabled: false),
        entry("HTTP 127.0.0.1:8088  Available · 21:18", enabled: false),
        entry("Start", enabled: false),
        entry("Stop"),
        entry("Restart"),
        entry("Check Now"),
        entry("Settings…"),
        entry("Quit"),
    ]

    @Test func theMenuItemIsChosenByItsExactTitle() {
        #expect(IconSearch.menuItem(titled: "Check Now", ownedBy: Self.application, among: Self.menu) == .item(8))
        #expect(IconSearch.menuItem(titled: "Stop", ownedBy: Self.application, among: Self.menu) == .item(6))
    }

    @Test func unsuitableElementsBeforeTheMenuItemAreSkipped() {
        // Чужой пункт с тем же названием, элемент другой роли и похожие названия стоят раньше нужного пункта.
        let entries = [
            Self.entry("Check Now", owner: Self.foreign),
            Self.entry("Check Now", role: "AXButton"),
            Self.entry("Check Now…"),
            Self.entry("check now"),
            Self.entry("Check"),
            Self.entry("Check Now"),
        ]
        #expect(IconSearch.menuItem(titled: "Check Now", ownedBy: Self.application, among: entries) == .item(5))
    }

    @Test func aDisabledMenuItemIsNotPressed() {
        #expect(IconSearch.menuItem(titled: "Start", ownedBy: Self.application, among: Self.menu) == .disabled)
    }

    @Test func aMissingMenuItemIsReported() {
        #expect(IconSearch.menuItem(titled: "View Logs", ownedBy: Self.application, among: Self.menu) == .absent)
        #expect(IconSearch.menuItem(titled: "Check Now", ownedBy: Self.application, among: []) == .absent)
        #expect(IconSearch.menuItem(titled: "Check Now", ownedBy: Self.application, among: [Self.entry("Check Now", owner: Self.foreign)]) == .absent)
    }

    @Test func theLinesOfTheMenuAreTheTitlesOfItsItemsFromTopToBottom() {
        let entries = Self.menu + [Self.entry("Clock", owner: Self.foreign), Self.entry("shell", role: "AXTextArea")]
        #expect(
            IconSearch.menuLines(ownedBy: Self.application, among: entries) == [
                "Process: Running", "SOCKS5 127.0.0.1:1080  Available · 21:18", "HTTP 127.0.0.1:8088  Available · 21:18",
                "Start", "Stop", "Restart", "Check Now", "Settings…", "Quit",
            ])
    }

    // MARK: - Порядок способов чтения

    @Test func theDescriptionOfTheFormerWayIsUsedWithoutTheSecondWay() {
        var asked = false
        let reading = IconSearch.reading(extras: .description("Wireproxy failed")) {
            asked = true
            return Self.stopped
        }
        #expect(reading == .description("Wireproxy failed"))
        #expect(!asked)
    }

    @Test func aRefusalOfAccessEndsTheReadingAtOnce() {
        var asked = false
        let reading = IconSearch.reading(extras: .refused("accessibility access is not granted to the launching program")) {
            asked = true
            return Self.stopped
        }
        #expect(reading == .notReadable("accessibility access is not granted to the launching program"))
        #expect(!asked)
    }

    @Test func withoutAStatusItemOfTheFormerWayTheSecondWayIsUsed() {
        let reading = IconSearch.reading(extras: .empty("the process has no status item")) { Self.stopped }
        #expect(reading == .description(Self.stopped))
    }

    @Test func whenNeitherWayFindsTheIconTheReasonOfTheFormerWayIsReported() {
        let reading = IconSearch.reading(extras: .empty("the process has no status item")) { nil }
        #expect(reading == .notReadable("the process has no status item"))
    }
}
