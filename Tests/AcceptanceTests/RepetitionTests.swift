import AppKit
import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxyManagerApp
import WireproxySystem

/// Тест повторения (R-19, FR-039, T148): одно и то же событие подаётся 10,
/// 100 и 1000 раз. Состояние после 1000 повторов по составу и размерам
/// коллекций совпадает с состоянием после 10, и ни одно число не растёт
/// вместе с числом событий. Обход — тот же, что у `StateInventoryTests`:
/// от делегата приложения, внутри супервизора и внутри планировщика проверок.
///
/// Счётчик событий — число, которое растёт ровно на одно и то же значение за
/// каждое событие: его прирост за повторы 100 — 1000 ровно в 10 раз больше,
/// чем за повторы 10 — 100. Время и PID такому соотношению не подчиняются.
/// Хранилище логов из сравнения исключено: его рост записями лога
/// предусмотрен спецификацией (FR-033) и ограничен пределами FR-035,
/// которые проверяют тесты хранилища.
@Suite(.serialized) struct RepetitionTests {
    typealias Inventory = StateInventoryTests
    typealias Report = StateInventoryTests.Report
    typealias Stand = AcceptanceStand

    static let points = [10, 100, 1000]

    /// Назначение следующей проверки планировщика.
    struct NextCheck: Sendable {
        var generation: CheckGeneration?
        var start: MonotonicInstant?
        var trigger: CheckTrigger?
        var timer: Bool
    }

    /// Объединённый отчёт: приложение, супервизор и планировщик проверок.
    static func state(_ delegate: AppDelegate, _ supervisor: Supervisor, _ scheduler: CheckScheduler) async -> Report {
        let parts: [(String, Report)] = [
            ("app", await MainActor.run { Inventory.report(of: delegate) }),
            ("supervisor", await Inventory.report(supervisor)),
            ("scheduler", await scheduler.inspectState { Inventory.report(of: $0) }),
        ]
        var merged = Report()
        for (prefix, part) in parts {
            merged.issues += part.issues.map { "\(prefix): \($0)" }
            for (path, value) in part.present { merged.present["\(prefix).\(path)"] = value }
            for (path, value) in part.flags { merged.flags["\(prefix).\(path)"] = value }
            for (path, value) in part.collections { merged.collections["\(prefix).\(path)"] = value }
            for (path, value) in part.numbers where !path.contains("logStore") { merged.numbers["\(prefix).\(path)"] = value }
        }
        return merged
    }

    /// Пути чисел, растущих ровно на одно значение за событие.
    static func counters(_ reports: [Report]) -> [String] {
        guard reports.count == 3 else { return [] }
        return reports[2].numbers.keys.sorted().filter { path in
            guard let first = reports[0].numbers[path], let second = reports[1].numbers[path], let third = reports[2].numbers[path]
            else { return false }
            let early = second - first
            return early != 0 && third - second == early * Double(points[2] - points[1]) / Double(points[1] - points[0])
        }
    }

    /// Различия двух отображений: ключ, значение в первом и во втором.
    static func difference<Value: Equatable>(_ first: [String: Value], _ second: [String: Value]) -> [String] {
        Set(first.keys).union(second.keys).sorted().compactMap { key in
            first[key] == second[key] ? nil : "\(key): \(first[key].map { "\($0)" } ?? "-") -> \(second[key].map { "\($0)" } ?? "-")"
        }
    }

    /// Подаёт событие до 10, 100 и 1000 повторов. Точка сравнения снимается
    /// сразу после последнего события точки, без ожидания таймеров: накопление,
    /// которое очистил бы таймер, видно в снимке. Спокойное состояние ждётся
    /// только перед серией — это исходное состояние, а не точка сравнения.
    /// Сравниваются все три точки; каждое событие проверяет, что оно обработано.
    @MainActor
    static func repeated(
        _ name: String, _ event: () async throws -> Void, quiet: () async -> Bool, state: () async -> Report
    ) async throws {
        #expect(await quiet(), "\(name): the scheduler did not settle before the series")
        var done = 0
        var reports: [Report] = []
        for point in points {
            while done < point {
                try await event()
                done += 1
            }
            reports.append(await state())
        }
        for report in reports {
            for issue in report.issues { Issue.record("\(issue) (after \(name))") }
        }
        let first = reports[0].excludingLogSegments
        for (point, report) in zip(points.dropFirst(), reports.dropFirst()) {
            let later = report.excludingLogSegments
            let present = Self.difference(first.present, later.present)
            let flags = Self.difference(first.flags, later.flags)
            let collections = Self.difference(first.collections, later.collections)
            #expect(present.isEmpty, "\(name): stored values differ after \(points[0]) and \(point) events: \(present)")
            #expect(flags.isEmpty, "\(name): flags differ after \(points[0]) and \(point) events: \(flags)")
            #expect(collections.isEmpty, "\(name): collection sizes differ after \(points[0]) and \(point) events: \(collections)")
        }
        let growing = counters(reports)
        #expect(growing.isEmpty, "\(name): values grow with the number of events: \(growing)")
        // Обход нашёл числа: иначе проверка счётчиков ничего бы не проверила.
        #expect(!reports[2].numbers.isEmpty)
    }

    /// Регрессия (ревью Polish №1, замечание 6): накопление, которое
    /// очищается, пока ждут спокойного состояния, обнаруживается — точки
    /// сравнения снимаются сразу после событий. Прежняя проверка ждала
    /// `quiet()` перед каждой точкой и накопления не видела.
    @MainActor
    @Test func accumulationClearedWhileWaitingForQuietIsFound() async throws {
        final class Pile { var items: [Int] = [] }
        let pile = Pile()
        await withKnownIssue("the growing collection must be reported") {
            try await Self.repeated(
                "synthetic", { pile.items.append(pile.items.count) },
                quiet: {
                    pile.items.removeAll()
                    return true
                },
                state: {
                    var report = Report()
                    report.collections["synthetic.items"] = pile.items.count
                    report.numbers["synthetic.fixed"] = 1
                    return report
                })
        }
    }

    /// Защитный: распознаватель находит счётчик событий и не принимает за него
    /// время, PID и неизменные значения.
    @Test func counterDetectionFindsOnlyValuesThatGrowWithEvents() {
        func report(_ numbers: [String: Double]) -> Report {
            var report = Report()
            report.numbers = numbers
            return report
        }
        let reports = [
            report(["counter": 10, "double": 20, "time": 1_000_000_123, "pid": 71_234, "fixed": 60]),
            report(["counter": 100, "double": 200, "time": 1_350_420_987, "pid": 71_301, "fixed": 60]),
            report(["counter": 1000, "double": 2000, "time": 9_870_004_561, "pid": 72_990, "fixed": 60]),
        ]
        #expect(Self.counters(reports) == ["counter", "double"])
    }

    /// Подтверждающий (T148): закрепляет поведение, реализованное в историях 1 — 4.
    @MainActor
    @Test(.timeLimit(.minutes(10))) func repeatedEventsDoNotAccumulateState() async throws {
        // Композиция собрана так же, как в приложении, во временном каталоге стенда.
        let stand = try Stand()
        defer { stand.cleanUp() }
        let delegate = AppDelegate()
        let composition: Composition = try #require(Inventory.stored("composition", of: delegate))
        // Адрес проверки — имя, которое не разрешается нигде: наружу запросов нет.
        stand.settings.set("https://check.wpm-test.invalid/generate_204", for: .checkURL)
        // Сборка выполняет Start (003, FR-001). Пути сняты до сборки: процесс
        // запускает команда Start этого теста, как и прежде.
        let paths = (stand.settings.string(for: .binaryPath), stand.settings.string(for: .configPath))
        stand.settings.set(nil, for: .binaryPath)
        stand.settings.set(nil, for: .configPath)
        composition.assemble(directory: stand.directory, store: stand.settings)
        let supervisor: Supervisor = try #require(Inventory.stored("supervisor", of: composition))
        let scheduler: CheckScheduler = try #require(Inventory.stored("scheduler", of: composition))
        let metrics: MetricsSession = try #require(Inventory.stored("metrics", of: composition))
        let logStore: SegmentedLogStore = try #require(Inventory.stored("logStore", of: composition))
        let logFeed: LogFeed = try #require(Inventory.stored("logFeed", of: composition))
        let startup: Task<CommandResult, Never> = try #require(Inventory.stored("startup", of: composition))
        func state() async -> Report { await Self.state(delegate, supervisor, scheduler) }
        func settled() async -> Bool { await stand.eventually { await scheduler.run == nil } }
        /// Проверки нет, таймеров окна и срока нет: остался только период.
        func quiet() async -> Bool {
            await stand.eventually(.seconds(30)) {
                let report = await scheduler.inspectState { Inventory.report(of: $0) }
                return ["run", "windowTimer", "deadlineTimer"].allSatisfy { report.present[$0] == false }
            }
        }

        // Пути возвращаются после конца Start, поставленного сборкой: без путей он отклонён.
        #expect(await startup.value == .rejected)
        stand.settings.set(paths.0, for: .binaryPath)
        stand.settings.set(paths.1, for: .configPath)
        #expect(await stand.eventually { await supervisor.start() == .accepted })
        #expect(await stand.eventually { await supervisor.status.process == .running })
        #expect(await stand.eventually { await scheduler.schedule.lastResult != nil })
        #expect(await settled())

        /// Метка начала последней проверки: меняется при каждой начатой проверке.
        func lastStart() async -> String {
            await scheduler.inspectState { String(describing: Mirror(reflecting: $0).descendant("lastStart") as Any) }
        }
        /// Назначение следующей проверки: поколение, срок, вид, наличие таймера.
        func nextCheck() async -> NextCheck {
            await scheduler.inspectState { scheduler in
                let mirror = Mirror(reflecting: scheduler)
                let schedule = mirror.descendant("schedule") as? CheckSchedule
                return NextCheck(
                    generation: schedule?.generation, start: schedule?.nextStart,
                    trigger: mirror.descendant("nextTrigger") as? CheckTrigger,
                    timer: mirror.descendant("nextTimer").flatMap(Inventory.unwrapped) != nil)
            }
        }
        func isOpen() -> Bool? { Mirror(reflecting: metrics).descendant("isOpen") as? Bool }

        // Открытие и закрытие меню: сбор показателей начинается и прекращается.
        try await Self.repeated("menu opened and closed", {
            metrics.menuOpened(await supervisor.status)
            #expect(isOpen() == true)
            metrics.menuClosed()
            #expect(isOpen() == false)
        }, quiet: quiet, state: state)

        // Check Now: команда принята, проверка начата и закончена.
        try await Self.repeated("Check Now", {
            #expect(await settled())
            let before = await lastStart()
            #expect(await scheduler.checkNow() == .accepted)
            #expect(await settled())
            #expect(await lastStart() != before)
        }, quiet: quiet, state: state)

        // Окно логов: открытие с чтением хранилища и закрытие — без показа на экране.
        try await Self.repeated("log window opened and closed", {
            let window = LogWindowController(store: logStore, feed: logFeed)
            window.load(status: await supervisor.status)
            #expect(Mirror(reflecting: window).descendant("model").flatMap(Inventory.unwrapped) != nil)
            window.unload()
            #expect(Mirror(reflecting: window).descendant("model").flatMap(Inventory.unwrapped) == nil)
        }, quiet: quiet, state: state)

        // Команды меню Stop и Start: каждая принята, полный цикл процесса.
        try await Self.repeated("Stop and Start", {
            #expect(await supervisor.stop() == .accepted)
            #expect(await supervisor.status.process == .stopped)
            #expect(await supervisor.start() == .accepted)
            #expect(await stand.eventually { await supervisor.status.process == .running })
            #expect(await settled())
        }, quiet: quiet, state: state)

        // Команда меню Restart: принята.
        try await Self.repeated("Restart", {
            #expect(await supervisor.restart() == .accepted)
            #expect(await stand.eventually { await supervisor.status.process == .running })
            #expect(await settled())
        }, quiet: quiet, state: state)

        // Выход из сна: прежний результат устарел, проверка назначена заново.
        // Последним: назначенная проверка пройдёт позже и не попадёт в другие серии.
        // Обработка каждого выхода из сна подтверждается: новая метка поколения
        // и назначена именно проверка после пробуждения, с новым сроком (FR-029).
        try await Self.repeated("system wake", {
            let before = await nextCheck()
            await scheduler.systemDidWake()
            let after = await nextCheck()
            #expect(after.generation != nil && after.generation != before.generation, "the wake did not start a new generation")
            #expect(after.trigger == .wake && after.timer, "no check after the wake is scheduled")
            #expect(after.start != nil && after.start != before.start, "the check after the wake has no new start")
        }, quiet: quiet, state: state)

        _ = await supervisor.stop()
    }
}
