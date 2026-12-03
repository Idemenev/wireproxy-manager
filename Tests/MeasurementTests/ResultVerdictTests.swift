import Foundation
import Testing
import TestSupport
import WireproxyCore
import wpm_measure

/// Вердикт замеров срока показа результата (P1.8; SC-004, FR-068): монотонные
/// наносекунды без округления; у каждого наблюдения — начало и конец.
/// PASS — первое полное наблюдение закончилось не позже предела; FAIL —
/// наблюдение без результата начато после предела; остальное — NOT COUNTED.
@Suite struct ResultVerdictTests {
    typealias Observation = ResultVerdict.Observation
    static let since: UInt64 = 1_000_000_000_000
    static let second: UInt64 = 1_000_000_000

    /// Наблюдение от `start` до `end` секунд после отсчёта.
    static func seen(_ start: Double, _ end: Double, _ content: ResultVerdict.Content) -> Observation {
        Observation(start: since + UInt64(start * 1e9), end: since + UInt64(end * 1e9), content: content)
    }

    static func manual(_ observations: [Observation]) -> ResultVerdict.Verdict {
        ResultVerdict.judge(observations, since: since, limit: 6 * second)
    }

    static func isNotCounted(_ verdict: ResultVerdict.Verdict) -> Bool {
        if case .notCounted = verdict { true } else { false }
    }

    static func isFail(_ verdict: ResultVerdict.Verdict) -> Bool {
        if case .fail = verdict { true } else { false }
    }

    @Test func aCompleteResultObservedWithinTheLimitPasses() {
        let verdict = Self.manual([Self.seen(0.1, 0.4, .incomplete), Self.seen(4.9, 5.2, .incomplete), Self.seen(5.2, 5.4, .complete)])
        #expect(verdict == .pass(elapsed: UInt64(5.4 * 1e9)))
    }

    @Test func aResultObservedExactlyAtTheLimitPasses() {
        let verdict = Self.manual([Self.seen(5.7, 5.9, .incomplete), Observation(start: Self.since + 5_900_000_000, end: Self.since + 6 * Self.second, content: .complete)])
        #expect(verdict == .pass(elapsed: 6 * Self.second))
    }

    @Test(arguments: [UInt64(1), 400_000])
    func aResultWhoseObservationEndsAfterTheLimitIsNotCountedWithoutRounding(late nanoseconds: UInt64) {
        // Наблюдение, увидевшее результат, кончилось чуть позже предела, а
        // наблюдение без результата начато до предела: когда показан результат, неизвестно.
        let complete = Observation(start: Self.since + 5_900_000_000, end: Self.since + 6 * Self.second + nanoseconds, content: .complete)
        #expect(Self.isNotCounted(Self.manual([Self.seen(5.6, 5.9, .incomplete), complete])))
    }

    @Test func aSlowObservationAcrossTheLimitIsNotCounted() {
        // Медленный обход средств доступности: наблюдение от 5,0 до 7,5 с.
        #expect(Self.isNotCounted(Self.manual([Self.seen(4.0, 5.0, .incomplete), Self.seen(5.0, 7.5, .complete)])))
    }

    @Test func anIncompleteObservationStartedAfterTheLimitFails() {
        #expect(Self.isFail(Self.manual([Self.seen(5.8, 6.1, .incomplete), Self.seen(6.2, 6.5, .incomplete), Self.seen(6.5, 6.7, .complete)])))
    }

    @Test func unreadableObservationsProveNothing() {
        #expect(Self.isNotCounted(Self.manual([Self.seen(0.1, 1.1, .unreadable), Self.seen(6.5, 7.5, .unreadable)])))
        // Нечитаемое наблюдение после предела — не доказательство опоздания.
        #expect(Self.isNotCounted(Self.manual([Self.seen(5.0, 5.5, .incomplete), Self.seen(6.5, 7.5, .unreadable)])))
    }

    @Test func noResultWithoutAnObservationAfterTheLimitIsNotCounted() {
        #expect(Self.isNotCounted(Self.manual([Self.seen(0.1, 0.3, .incomplete), Self.seen(5.6, 5.9, .incomplete)])))
    }

    @Test func theAutomaticLimitIsSixtySixSeconds() {
        let limit = 66 * Self.second
        #expect(ResultVerdict.judge([Self.seen(64.5, 64.8, .incomplete), Self.seen(64.8, 65.9, .complete)], since: Self.since, limit: limit) == .pass(elapsed: UInt64(65.9 * 1e9)))
        #expect(Self.isNotCounted(ResultVerdict.judge([Self.seen(65.9, 65.95, .incomplete), Self.seen(65.95, 66.0000001, .complete)], since: Self.since, limit: limit)))
        #expect(Self.isFail(ResultVerdict.judge([Self.seen(66.1, 66.3, .incomplete)], since: Self.since, limit: limit)))
    }

    // MARK: - Полнота строк прокси

    static let http = InstanceRecord.Proxy(kind: .http, host: "127.0.0.1", port: 8088, usernameVariable: nil, passwordVariable: nil)
    static let socks = InstanceRecord.Proxy(
        kind: .socks5, host: "127.0.0.1", port: 1080, usernameVariable: "WIREPROXY_MANAGER_SOCKS5_USERNAME_1",
        passwordVariable: "WIREPROXY_MANAGER_SOCKS5_PASSWORD_1")
    static let expected = [socks, http]
    static let timedOut = "Connection timed out"

    static func menu(_ proxies: [(String, String?)]) -> [String] {
        ["Process: Running"] + proxies.flatMap { [$0.0] + ($0.1.map { [$0] } ?? []) } + ["Start", "Stop", "Restart", "Check Now", "Settings…", "Quit"]
    }

    @Test func everyProxyOfTheRecordUnavailableWithItsReasonIsComplete() {
        let titles = Self.menu([("SOCKS5 127.0.0.1:1080  Unavailable · 21:18", Self.timedOut), ("HTTP 127.0.0.1:8088  Unavailable · 21:18", Self.timedOut)])
        #expect(ProxySet.isComplete(titles, expected: Self.expected))
    }

    @Test func aMissingLineIsIncomplete() {
        // Обход пропустил вторую строку прокси.
        let titles = Self.menu([("SOCKS5 127.0.0.1:1080  Unavailable · 21:18", Self.timedOut)])
        #expect(!ProxySet.isComplete(titles, expected: Self.expected))
    }

    @Test func aLineOfAnotherAddressIsIncomplete() {
        let titles = Self.menu([("SOCKS5 127.0.0.1:1081  Unavailable · 21:18", Self.timedOut), ("HTTP 127.0.0.1:8088  Unavailable · 21:18", Self.timedOut)])
        #expect(!ProxySet.isComplete(titles, expected: Self.expected))
    }

    @Test(arguments: [("Connection failed" as String?), nil])
    func anotherReasonOrNoReasonIsIncomplete(reason: String?) {
        let titles = Self.menu([("SOCKS5 127.0.0.1:1080  Unavailable · 21:18", reason), ("HTTP 127.0.0.1:8088  Unavailable · 21:18", Self.timedOut)])
        #expect(!ProxySet.isComplete(titles, expected: Self.expected))
    }

    @Test func anAvailableProxyIsIncomplete() {
        let titles = Self.menu([("SOCKS5 127.0.0.1:1080  Available · 21:18", nil), ("HTTP 127.0.0.1:8088  Unavailable · 21:18", Self.timedOut)])
        #expect(!ProxySet.isComplete(titles, expected: Self.expected))
    }

    @Test func anIPv6AddressIsInBrackets() {
        let proxy = InstanceRecord.Proxy(kind: .http, host: "::1", port: 8088, usernameVariable: nil, passwordVariable: nil)
        #expect(ProxySet.isComplete(Self.menu([("HTTP [::1]:8088  Unavailable · 21:18", Self.timedOut)]), expected: [proxy]))
    }

    @Test func anEmptyExpectedSetIsNeverComplete() {
        #expect(!ProxySet.isComplete(Self.menu([("HTTP 127.0.0.1:8088  Unavailable · 21:18", Self.timedOut)]), expected: []))
    }
}

/// Наблюдение результата (P1.8, повторное ревью): общий бюджет средств
/// доступности взведён до измеряемого нажатия, а невыполненный запрос при
/// просмотре меню — ошибка наблюдения, а не отсутствие результата.
/// Средства доступности не вызываются: запросы задаются замыканиями.
@Suite struct ObservationReadingTests {
    static let budget: UInt64 = 15_000_000_000

    /// Основной дисплей 1440×900 с началом в левом верхнем углу.
    static let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func theBudgetIsArmedBeforeTheMeasuredPress() {
        var armed: [UInt64] = []
        let started = ResultWatch.begin(
            given: nil, budget: Self.budget, now: { 1_000 }, arm: { armed.append($0) }, prepare: {},
            press: {
                // Нажатие может зависнуть внутри AXPress: срок к этому моменту уже взведён.
                #expect(armed == [1_000 + Self.budget])
                return .success(2_000)
            })
        #expect(armed.count == 1)
        guard case .success(let value) = started else {
            Issue.record("the press failed")
            return
        }
        #expect(value.since == 2_000)
        #expect(value.deadline == 1_000 + Self.budget)
    }

    /// Повторное ревью T112: меню, не открывшееся сразу после измеряемого
    /// нажатия, открывается снова в следующем наблюдении — в пределах того же
    /// общего бюджета; одна неудачная попытка не делает нечитаемым весь замер.
    @Test func aMenuThatDidNotOpenIsOpenedAgainForTheNextObservation() {
        var attempts = 0
        let opened = ResultWatch.observedMenu(Int?.none, withMenu: true) {
            attempts += 1
            return 7
        }
        #expect(opened == 7)
        #expect(attempts == 1)
    }

    @Test func anOpenMenuIsKeptAndNoMenuIsOpenedWithoutTheMenuParameter() {
        var attempts = 0
        #expect(ResultWatch.observedMenu(5, withMenu: true) { attempts += 1; return 7 } == 5)
        #expect(ResultWatch.observedMenu(Int?.none, withMenu: false) { attempts += 1; return 7 } == nil)
        #expect(attempts == 0)
    }

    @Test func aGivenStartArmsTheBudgetFromIt() {
        var armed: [UInt64] = []
        let started = ResultWatch.begin(given: 500, budget: Self.budget, now: { 1_000 }, arm: { armed.append($0) }, prepare: {}, press: nil)
        #expect(armed == [500 + Self.budget])
        guard case .success(let value) = started else {
            Issue.record("no start")
            return
        }
        #expect(value.since == 500)
        #expect(value.deadline == 500 + Self.budget)
    }

    /// Окно меню высотой 30 точек: пункты 1, 2, 3 по 10 точек.
    static func scan(
        probe: @escaping (CGFloat) -> IconSearch.Probe<Int>, role: @escaping (Int) -> String? = { _ in "AXMenuItem" },
        owner: @escaping (Int) -> Int32? = { _ in 7 }
    ) -> (entries: [IconSearch.MenuEntry], elements: [Int], failed: Bool) {
        IconSearch.menuScan(
            windows: [CGRect(x: 0, y: 0, width: 100, height: 30)], screens: [Self.screen], step: 6, ownedBy: 7, probe: { _, y in probe(y) }, owner: owner,
            same: { $0 == $1 }, role: role, title: { "item \($0)" }, isEnabled: { _ in true })
    }

    @Test func aFailedRequestAtAPointOfTheMenuIsReported() {
        let found = Self.scan { y in y >= 10 && y < 20 ? .failed : .element(Int(y / 10) + 1) }
        #expect(found.failed)
    }

    @Test func aFailedAttributeReadIsReported() {
        let found = Self.scan(probe: { .element(Int($0 / 10) + 1) }, role: { $0 == 2 ? nil : "AXMenuItem" })
        #expect(found.failed)
    }

    /// Сценарий повторного ревью: настройка средств доступности медленнее
    /// бюджета. Таймер взведён до создания системного элемента и до
    /// `AXUIElementSetMessagingTimeout`, в обоих способах начала отсчёта.
    @Test(arguments: [true, false])
    func theBudgetIsArmedBeforeAccessibilityIsSetUp(pressing: Bool) {
        var armed: [UInt64] = []
        var prepared = false
        _ = ResultWatch.begin(
            given: pressing ? nil : 500, budget: Self.budget, now: { 1_000 }, arm: { armed.append($0) },
            prepare: {
                #expect(armed.count == 1)
                prepared = true
            },
            press: pressing ? { .success(2_000) } : nil)
        #expect(prepared)
    }

    /// Сценарий повторного ревью: `AXUIElementGetPid` не выполнен для строки
    /// HTTP-прокси — строка не чужая, а непрочитанная.
    @Test func aFailedOwnerReadIsReported() {
        let found = Self.scan(probe: { .element(Int($0 / 10) + 1) }, owner: { $0 == 2 ? nil : 7 })
        #expect(found.failed)
    }

    @Test func aFailedOwnerReadOfAProxyLineAfterTheLimitIsNotCountedRatherThanFailed() {
        let socks = "SOCKS5 127.0.0.1:1080  Unavailable · 21:18"
        let http = "HTTP 127.0.0.1:8088  Unavailable · 21:18"
        let lines = ResultVerdictTests.menu([(socks, ResultVerdictTests.timedOut), (http, ResultVerdictTests.timedOut)])
        // Владелец строки HTTP-прокси не прочитан: обход её не включает.
        let httpIndex = lines.firstIndex(of: http)!
        let found = IconSearch.menuScan(
            windows: [CGRect(x: 0, y: 0, width: 100, height: CGFloat(lines.count * 10))], screens: [Self.screen], step: 10, ownedBy: 7,
            probe: { _, y in .element(Int(y / 10)) }, owner: { $0 == httpIndex ? nil : 7 }, same: { $0 == $1 }, role: { _ in "AXMenuItem" },
            title: { lines[$0] }, isEnabled: { _ in true })
        let titles = IconSearch.menuLines(ownedBy: 7, among: found.entries)
        #expect(!titles.contains(http))
        let content = ResultWatch.classify(
            .description("Wireproxy running, connection unavailable"), menu: (titles: titles, failed: found.failed), withMenu: true,
            wanted: "Wireproxy running, connection unavailable", proxies: ResultVerdictTests.expected)
        #expect(ResultVerdictTests.isNotCounted(ResultVerdictTests.manual([ResultVerdictTests.seen(6.5, 6.6, content)])))
    }

    @Test func aFailedEnabledReadIsReported() {
        let found = IconSearch.menuScan(
            windows: [CGRect(x: 0, y: 0, width: 100, height: 30)], screens: [Self.screen], step: 6, ownedBy: 7, probe: { _, y in .element(Int(y / 10) + 1) },
            owner: { _ in 7 }, same: { $0 == $1 }, role: { _ in "AXMenuItem" }, title: { "item \($0)" }, isEnabled: { $0 == 3 ? nil : true })
        #expect(found.failed)
    }

    // MARK: - Точки вне дисплеев (диагностика T112, 2026-12-03)

    /// Окно меню и второе окно, начинающееся выше экрана, как в диагностике на
    /// macOS 27.2.1: (842, 34, 325×270) и (767, −41, 475×420). Пункты — по 10
    /// точек от y = 40; в точках вне дисплеев поиск элемента отвечает отказом.
    static func scanAroundTheMenu(screens: [CGRect]?, failAt failing: (CGFloat) -> Bool = { $0 < 0 })
        -> (entries: [IconSearch.MenuEntry], elements: [Int], failed: Bool)
    {
        IconSearch.menuScan(
            windows: [CGRect(x: 842, y: 34, width: 325, height: 270), CGRect(x: 767, y: -41, width: 475, height: 420)], screens: screens,
            step: 6, ownedBy: 7,
            probe: { _, y in
                if failing(y) { return .failed }
                return y >= 40 && y < 300 ? .element(Int((y - 40) / 10)) : .nothing
            },
            owner: { _ in 7 }, same: { $0 == $1 }, role: { _ in "AXMenuItem" }, title: { "item \($0)" }, isEnabled: { _ in true })
    }

    @Test func pointsAboveTheScreenAreNotProbed() {
        // Сценарий диагностики: отказ только в точках выше экрана — ни один пункт не потерян.
        let found = Self.scanAroundTheMenu(screens: [Self.screen])
        #expect(!found.failed)
        #expect(found.entries.count == 26)
    }

    @Test func aFailureAtAPointOnTheScreenIsStillAFailure() {
        let found = Self.scanAroundTheMenu(screens: [Self.screen], failAt: { $0 > 100 && $0 < 106 })
        #expect(found.failed)
    }

    @Test func withoutTheListOfDisplaysTheScanFails() {
        // Список дисплеев не получен: какие точки на экране, неизвестно — наблюдение не засчитывается.
        let found = Self.scanAroundTheMenu(screens: nil, failAt: { _ in false })
        #expect(found.failed)
    }

    @Test func aDisplayAboveTheMainOneIsProbedToo() {
        // Дисплей над основным — с отрицательными координатами: точки на нём опрашиваются, отказ — ошибка.
        let above = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        #expect(Self.scanAroundTheMenu(screens: [Self.screen, above]).failed)
        #expect(!Self.scanAroundTheMenu(screens: [Self.screen, above], failAt: { $0 < -1080 }).failed)
    }

    @Test func aPointWithoutAnElementIsNotAFailure() {
        let found = Self.scan { y in y >= 10 && y < 20 ? .nothing : .element(Int(y / 10) + 1) }
        #expect(!found.failed)
        #expect(found.entries.map(\.title) == ["item 1", "item 3"])
    }

    @Test func aMenuReadWithAFailedRequestAfterTheLimitIsNotCountedRatherThanFailed() {
        // Строки второго прокси нет, потому что запрос не выполнен: состояние неизвестно.
        let titles = ResultVerdictTests.menu([("SOCKS5 127.0.0.1:1080  Unavailable · 21:18", ResultVerdictTests.timedOut)])
        let content = ResultWatch.classify(
            .description("Wireproxy running, connection unavailable"), menu: (titles: titles, failed: true), withMenu: true,
            wanted: "Wireproxy running, connection unavailable", proxies: ResultVerdictTests.expected)
        #expect(content == .unreadable)
        let verdict = ResultVerdictTests.manual([ResultVerdictTests.seen(6.5, 6.6, content)])
        #expect(ResultVerdictTests.isNotCounted(verdict))
    }

    @Test func aReliableMenuReadWithoutTheResultAfterTheLimitFails() {
        let titles = ResultVerdictTests.menu([("SOCKS5 127.0.0.1:1080  Unavailable · 21:18", ResultVerdictTests.timedOut)])
        let content = ResultWatch.classify(
            .description("Wireproxy running, connection unavailable"), menu: (titles: titles, failed: false), withMenu: true,
            wanted: "Wireproxy running, connection unavailable", proxies: ResultVerdictTests.expected)
        #expect(content == .incomplete)
        #expect(ResultVerdictTests.isFail(ResultVerdictTests.manual([ResultVerdictTests.seen(6.5, 6.6, content)])))
    }
}
