import ApplicationServices
import Darwin
import Foundation
import WireproxyCore
import WireproxySystem

/// Наблюдение результата проверки соединения для замеров срока (P1.8;
/// SC-004, FR-068).
///
///   wpm-measure observe --pid <PID Manager> [--app-directory <каталог>] --limit-ms <мс> --budget-ms <мс>
///       (--press <пункт> --expect <описание> --menu | --since-ns <ns>) --wait <описание>
///
/// Каждое наблюдение — чтение значка, а с `--menu` ещё и строк меню при
/// открытом меню; у наблюдения монотонные отметки начала и конца. Полный
/// результат: значок `--wait`, а с `--menu` — ещё и каждый прокси записи
/// экземпляра `Unavailable` с причиной `Connection timed out`. Без `--menu`
/// строки меню читаются один раз после смены значка (`menu_complete=`).
///
/// Весь сбор ограничен `--budget-ms`: с `--since-ns` — от этой отметки, с
/// нажатием — от запуска, до первого вызова средств доступности. По сроку
/// отдельный таймер печатает `verdict=NOT_COUNTED` и завершает процесс, даже
/// если вызов средств доступности завис, в том числе в самом нажатии. Коды: 0 PASS, 1 FAIL, 2 NOT COUNTED, 3 значок не читается.
package enum ResultWatch {
    static let usage =
        "wpm-measure observe --pid <PID> [--app-directory <directory>] --limit-ms <ms> --budget-ms <ms> (--press <item> --expect <description> --menu | --since-ns <ns>) --wait <description>"
    static let reason = "Connection timed out"
    /// Шаг между наблюдениями.
    static let pause: UInt32 = 20_000

    static func run(_ arguments: [String]) -> Int32? {
        guard let pid = value(of: "--pid", in: arguments).flatMap({ Int32($0) }), pid > 0,
            let limit = value(of: "--limit-ms", in: arguments).flatMap({ UInt64($0) }), limit > 0,
            let budget = value(of: "--budget-ms", in: arguments).flatMap({ UInt64($0) }), budget > limit,
            let wanted = value(of: "--wait", in: arguments)
        else { return nil }
        let pressed = value(of: "--press", in: arguments)
        let expected = value(of: "--expect", in: arguments)
        let given = value(of: "--since-ns", in: arguments).flatMap { UInt64($0) }
        let withMenu = arguments.contains("--menu")
        // Либо нажатие, либо заданный отсчёт.
        guard (pressed != nil) != (given != nil), !withMenu || pressed != nil else { return nil }
        setlinebuf(stdout)

        let directory = value(of: "--app-directory", in: arguments).map { URL(fileURLWithPath: $0) } ?? AppDirectory.defaultURL()
        let proxies: [InstanceRecord.Proxy]
        switch InstanceAccess.open(directory) {
        case .success(let opened):
            close(opened.directory)
            proxies = opened.record.proxies
        case .failure(let refusal):
            print("reason=\(refusal.reason)")
            print("verdict=NOT_COUNTED")
            return 2
        }
        print("expected_proxies=\(proxies.map(ProxySet.prefix(of:)).joined(separator: "; "))")
        let started = begin(
            given: given, budget: budget * 1_000_000, now: ProcessWatch.now, arm: armBudget,
            prepare: { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), IconWatch.messagingTimeout) },
            press: pressed.map { item in
                {
                    IconWatch.press(item, expecting: expected, pid: pid).map(\.nanoseconds)
                }
            })
        let since: UInt64
        let deadline: UInt64
        switch started {
        case .success(let value): (since, deadline) = value
        case .failure(let failure): return failure.code
        }
        let limitNanoseconds = limit * 1_000_000

        let openMenu = { () -> IconWatch.OpenMenu? in
            let opened = IconWatch.openMenu(pid: pid)
            if opened == nil { print("menu=not_opened") }
            return opened
        }
        // Меню открывается в первом наблюдении, а если не открылось — снова в
        // следующем: сразу после нажатия пункта прежнее меню может ещё закрываться.
        // Все попытки — в пределах общего бюджета.
        var menu: IconWatch.OpenMenu?
        var observations: [ResultVerdict.Observation] = []
        while ProcessWatch.now() < deadline {
            menu = observedMenu(menu, withMenu: withMenu, open: openMenu)
            let start = ProcessWatch.now()
            let reading = IconWatch.read(pid: pid)
            var titles: [String] = []
            if let open = menu {
                let scanned = IconWatch.scan(button: open.button, known: open.known, pid: pid)
                titles = IconSearch.menuLines(ownedBy: pid, among: scanned.entries)
                menu = scanned
            }
            let end = ProcessWatch.now()
            let content = classify(
                reading, menu: withMenu ? menu.map { (titles: titles, failed: $0.failed) } : nil, withMenu: withMenu, wanted: wanted,
                proxies: proxies)
            observations.append(.init(start: start, end: end, content: content))
            // Прочитанное описание значка — в конце строки: по нему подтверждается фаза (P1.8).
            var line = "observation start_ns=\(start) end_ns=\(end) content=\(content.rawValue)"
            if case .description(let text) = reading { line += " icon=\(text)" }
            print(line)
            if content == .complete { break }
            if content == .incomplete, start > since + limitNanoseconds { break }
            usleep(pause)
        }
        if let open = menu {
            for line in IconSearch.menuLines(ownedBy: pid, among: open.entries) { print("menu_item=\(line)") }
            IconWatch.close(open)
        } else if !withMenu, observations.last?.content == .complete {
            // Строки меню — до возобновления процесса, после смены значка.
            if let open = IconWatch.openMenu(pid: pid) {
                let titles = IconSearch.menuLines(ownedBy: pid, among: open.entries)
                for line in titles { print("menu_item=\(line)") }
                print("menu_complete=\(ProxySet.isComplete(titles, expected: proxies, reason: reason) ? "yes" : "no")")
                IconWatch.close(open)
            } else {
                print("menu_complete=unreadable")
            }
        }
        print("since_ns=\(since)")
        switch ResultVerdict.judge(observations, since: since, limit: limitNanoseconds) {
        case .pass(let elapsed):
            print("elapsed_ns=\(elapsed)")
            print("verdict=PASS")
            return 0
        case .fail(let text):
            print("reason=\(text)")
            print("verdict=FAIL")
            return 1
        case .notCounted(let text):
            print("reason=\(text)")
            print("verdict=NOT_COUNTED")
            return 2
        }
    }

    /// Начало отсчёта: нажатие пункта меню либо заданная отметка. Возвращает
    /// отметку начала и срок общего бюджета. Бюджет взводится до первого
    /// обращения к средствам доступности (`prepare`) и до нажатия — от
    /// текущего момента, а с заданной отметкой — от неё: зависание в настройке,
    /// в подготовке нажатия и в самом `AXPress` кончается NOT COUNTED по сроку.
    package static func begin(
        given: UInt64?, budget: UInt64, now: () -> UInt64, arm: (UInt64) -> Void, prepare: () -> Void,
        press: (() -> Result<UInt64, IconWatch.PressFailure>)?
    ) -> Result<(since: UInt64, deadline: UInt64), IconWatch.PressFailure> {
        // Срок — до любого обращения к средствам доступности, включая
        // создание системного элемента и настройку срока ожидания (`prepare`).
        // swift-format-ignore: NeverForceUnwrap
        let deadline = press == nil ? given! + budget : now() + budget
        arm(deadline)
        prepare()
        guard let press else {
            // swift-format-ignore: NeverForceUnwrap
            return .success((given!, deadline))
        }
        return press().map { ($0, deadline) }
    }

    /// Меню для очередного наблюдения: открытое либо новая попытка открыть.
    package static func observedMenu<Menu>(_ current: Menu?, withMenu: Bool, open: () -> Menu?) -> Menu? {
        guard withMenu else { return nil }
        return current ?? open()
    }

    /// Что говорит одно наблюдение. `menu` — строки открытого меню и признак
    /// невыполненного запроса при их просмотре; `nil` — меню не открыто.
    package static func classify(
        _ reading: IconSearch.Reading, menu: (titles: [String], failed: Bool)?, withMenu: Bool, wanted: String, proxies: [InstanceRecord.Proxy]
    ) -> ResultVerdict.Content {
        switch reading {
        case .notReadable:
            return .unreadable
        case .description(let text):
            guard withMenu else { return text == wanted ? .complete : .incomplete }
            // Невыполненный запрос при просмотре меню: недостающая строка может
            // быть пропущена обходом, и о результате наблюдение ничего не говорит.
            guard let menu, !menu.titles.isEmpty, !menu.failed else { return .unreadable }
            return text == wanted && ProxySet.isComplete(menu.titles, expected: proxies, reason: reason) ? .complete : .incomplete
        }
    }

    /// Общий бюджет: таймер на отдельной очереди завершает процесс, даже если
    /// основной поток стоит в зависшем вызове.
    static func armBudget(_ deadline: UInt64) {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
        timer.schedule(deadline: DispatchTime(uptimeNanoseconds: deadline))
        timer.setEventHandler {
            let text = "result=budget_exceeded\nverdict=NOT_COUNTED\n"
            fflush(stdout)
            _ = text.withCString { write(1, $0, strlen($0)) }
            _exit(2)
        }
        timer.resume()
        budgetTimer = timer
    }

    /// Таймер бюджета живёт до конца процесса.
    nonisolated(unsafe) static var budgetTimer: DispatchSourceTimer?
}
