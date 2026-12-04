import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Сбор показателей при открытом меню (FR-030 — FR-032, FR-046, SC-012; R-13;
/// сценарии 1 — 5 истории 4) на подставных часах: два замера с интервалом
/// 1 секунда, первое значение через 1 секунду после открытия, далее каждые
/// 5 секунд; при закрытом меню замеров и таймеров нет.
@MainActor
@Suite struct MetricsSessionTests {
    nonisolated static let pid: Int32 = 4242
    nonisolated static let start = ProcessStartTime(seconds: 1_796_299_588, microseconds: 250_000)
    nonisolated static let marker = "6F1B2C3D-0000-4000-8000-00000000E001"
    nonisolated static let token = ProcessToken(pid: pid, pidVersion: 7, words: Array(repeating: 1, count: 8))

    nonisolated static func status(
        _ process: ProcessState = .running, marker: String = MetricsSessionTests.marker, pid: Int32 = MetricsSessionTests.pid,
        confirmed: Bool = true
    ) -> SupervisorStatus {
        let record = InstanceRecord.launching(
            bootSessionUUID: "TEST-BOOT-SESSION", launchMarker: marker, executablePath: "/Users/tester/awg-wireproxy/build/wireproxy",
            listeners: [], proxies: []
        ).running(pid: pid, pidVersion: 7, processStartTime: start)
        let managed = ManagedProcess(
            identity: record, token: token, origin: .launched,
            startedAt: Date(timeIntervalSince1970: 1_796_299_588.25), listeners: [], proxies: [], output: .receiving)
        let hasProcess = process == .running || process == .stopping
        return SupervisorStatus(process: process, notice: nil, isPreparingRestart: false, managed: hasProcess && confirmed ? managed : nil)
    }

    @MainActor
    final class Stand {
        let clock = FakeClock()
        let reader = FakeMetricsReader()
        let inspector = FakeProcessInspector()
        var published: [MetricsSnapshot?] = []
        var session: MetricsSession!

        /// Доставка в главный поток, отложенная до явного `runDeliveries`; `nil` — сразу.
        final class Deliveries: @unchecked Sendable {
            var pending: [@Sendable () -> Void] = []
        }

        let deliveries: Deliveries?

        init(deferred: Bool = false) {
            let deliveries = deferred ? Deliveries() : nil
            self.deliveries = deliveries
            inspector.setDefaultToken(.success(MetricsSessionTests.token))
            session = MetricsSession(
                reader: reader, inspector: inspector, clock: clock,
                deliver: { block in if let deliveries { deliveries.pending.append(block) } else { block() } }
            ) { [unowned self] in
                self.published.append($0)
            }
        }

        /// Выполняет отложенные доставки — как цикл событий после выхода из обратного вызова.
        func runDeliveries() {
            while let deliveries, !deliveries.pending.isEmpty { deliveries.pending.removeFirst()() }
        }

        /// Процессорное время процесса на этот момент, секунды.
        func setCPU(_ seconds: Double, footprint: UInt64 = 157_286_400) {
            reader.setUsage(
                ProcessUsage(cpuTimeNanoseconds: UInt64(seconds * 1e9), physicalFootprintBytes: footprint), forPID: MetricsSessionTests.pid)
        }

        var cpu: Double? { session.snapshot?.metrics?.cpuPercent }
    }

    @Test func theFirstValueComesAfterOneSecondAndTheNextEveryFiveSeconds() throws {
        let s = Stand()
        let opened = s.clock.now()
        s.setCPU(10)
        s.session.menuOpened(Self.status())
        #expect(s.reader.calls.count == 1)
        #expect(s.session.snapshot == nil)
        #expect(s.clock.pendingDeadlines == [opened.advanced(by: .seconds(1))])

        s.setCPU(10.5)
        s.clock.advance(by: .seconds(1))
        let first = try #require(s.cpu)
        #expect(abs(first - 50) < 0.001)
        #expect(s.session.snapshot?.instance == Self.marker)
        #expect(s.clock.pendingDeadlines == [opened.advanced(by: .seconds(6))])

        // Следующий интервал — 5 секунд от срока предыдущего замера.
        s.setCPU(15.5)
        s.clock.advance(by: .seconds(5))
        #expect(abs((s.cpu ?? 0) - 100) < 0.001)
        #expect(s.clock.pendingDeadlines == [opened.advanced(by: .seconds(11))])
        #expect(s.reader.calls.count == 3)
    }

    @Test func closingTheMenuStopsTheCollection() {
        let s = Stand()
        s.setCPU(1)
        s.session.menuOpened(Self.status())
        s.clock.advance(by: .seconds(6))
        #expect(s.session.snapshot != nil)

        s.session.menuClosed()
        #expect(s.session.snapshot == nil)
        #expect(s.published.last == .some(nil))
        #expect(s.clock.pendingTimerCount == 0)
        let calls = s.reader.calls.count
        s.clock.advance(by: .seconds(600))
        #expect(s.reader.calls.count == calls)
    }

    @Test func valuesFromBeforeTheMenuWasClosedAreNotShownAgain() throws {
        let s = Stand()
        s.setCPU(0)
        s.session.menuOpened(Self.status())
        s.setCPU(1)
        s.clock.advance(by: .seconds(1))
        #expect(s.cpu != nil)
        s.session.menuClosed()

        // Повторное открытие: до нового интервала значений нет, затем — свежие (FR-046).
        s.clock.advance(by: .seconds(30))
        s.setCPU(1)
        s.session.menuOpened(Self.status())
        #expect(s.session.snapshot == nil)
        s.setCPU(1.2)
        s.clock.advance(by: .seconds(1))
        #expect(abs(try #require(s.cpu) - 20) < 0.001)
    }

    @Test(arguments: [ProcessState.stopped, .failed(.exitCode(1)), .failed(.launchError), .starting])
    func aProcessThatIsNotRunningHasNoMetrics(process: ProcessState) {
        let s = Stand()
        s.setCPU(1)
        s.session.menuOpened(Self.status(process))
        s.clock.advance(by: .seconds(10))
        #expect(s.reader.calls.isEmpty)
        #expect(s.clock.pendingTimerCount == 0)
        #expect(s.session.snapshot == nil)
    }

    @Test func aProcessWithoutConfirmedOwnershipHasNoMetrics() {
        let s = Stand()
        s.setCPU(1)
        s.session.menuOpened(Self.status(confirmed: false))
        s.clock.advance(by: .seconds(10))
        #expect(s.reader.calls.isEmpty)
        #expect(s.session.snapshot == nil)
    }

    @Test func aChangeOfTheProcessWhileTheMenuIsOpenStartsAgainOrStops() throws {
        let s = Stand()
        let opened = s.clock.now()
        s.setCPU(1)
        s.session.menuOpened(Self.status())
        s.clock.advance(by: .seconds(1))
        #expect(s.session.snapshot != nil)

        // Процесс остановлен: значения убраны, сбор прекращён.
        s.session.statusChanged(Self.status(.stopped))
        #expect(s.session.snapshot == nil)
        #expect(s.clock.pendingTimerCount == 0)

        // Новый экземпляр: заново два замера, первое значение через секунду.
        s.clock.advance(by: .seconds(3))
        s.session.statusChanged(Self.status(marker: "6F1B2C3D-0000-4000-8000-00000000E002"))
        #expect(s.clock.pendingDeadlines == [opened.advanced(by: .seconds(5))])
        s.clock.advance(by: .seconds(1))
        #expect(s.session.snapshot?.instance == "6F1B2C3D-0000-4000-8000-00000000E002")

        // То же состояние повторно — цикл не начинается заново.
        let deadlines = s.clock.pendingDeadlines
        s.session.statusChanged(Self.status(marker: "6F1B2C3D-0000-4000-8000-00000000E002"))
        #expect(s.clock.pendingDeadlines == deadlines)
    }

    // MARK: - Регрессии первоначального ревью US4

    /// Токен процесса по тому же PID после `exec`: версия PID другая.
    static let replaced = ProcessToken(pid: pid, pidVersion: 8, words: Array(repeating: 2, count: 8))

    /// Замечание 1: другой процесс под тем же PID (здесь — с другой версией PID) не измеряется.
    @Test func aProcessWithAnotherTokenUnderTheSamePIDIsNotMeasured() {
        let s = Stand()
        s.inspector.setDefaultToken(.success(Self.replaced))
        s.setCPU(1)
        s.session.menuOpened(Self.status())
        s.setCPU(2)
        s.clock.advance(by: .seconds(6))
        #expect(s.session.snapshot?.metrics == nil)
        #expect(s.session.snapshot?.reading == .notOwned)
    }

    /// Замечания 1 и 2: программа под тем же PID заменена через `exec` — строка скрыта, замеров нет.
    @Test func aProgramReplacedThroughExecHidesTheMetrics() {
        let s = Stand()
        s.setCPU(1)
        s.session.menuOpened(Self.status())
        s.setCPU(2)
        s.clock.advance(by: .seconds(1))
        #expect(s.session.snapshot?.metrics != nil)

        s.inspector.setDefaultToken(.success(Self.replaced))
        s.setCPU(3)
        s.clock.advance(by: .seconds(5))
        #expect(s.session.snapshot == MetricsSnapshot(instance: Self.marker, reading: .notOwned))
        let calls = s.reader.calls.count
        s.clock.advance(by: .seconds(60))
        #expect(s.reader.calls.count == calls)
        #expect(s.clock.pendingTimerCount == 0)
    }

    /// Замечание 2: процесса больше нет — строка скрыта.
    @Test func aProcessThatIsGoneHidesTheMetrics() {
        let s = Stand()
        s.setCPU(1)
        s.session.menuOpened(Self.status())
        s.clock.advance(by: .seconds(1))
        s.inspector.setDefaultToken(.failure(.noSuchProcess))
        s.clock.advance(by: .seconds(5))
        #expect(s.session.snapshot?.reading == .notOwned)
    }

    /// Замечание 2: замер не удался — прежние значения не показываются как текущие.
    @Test func aFailedReadingClearsThePreviousValues() {
        let s = Stand()
        s.setCPU(1)
        s.session.menuOpened(Self.status())
        s.setCPU(2)
        s.clock.advance(by: .seconds(1))
        #expect(s.session.snapshot?.metrics != nil)

        s.reader.setUsage(nil, forPID: Self.pid)
        s.clock.advance(by: .seconds(5))
        #expect(s.session.snapshot == MetricsSnapshot(instance: Self.marker, reading: .unavailable))
    }

    /// Замечание 3: следующий замер — через 5 секунд от фактического времени предыдущего.
    @Test func theNextMeasurementCountsFromTheActualTimeOfThePreviousOne() {
        let s = Stand()
        let opened = s.clock.now()
        s.setCPU(1)
        s.session.menuOpened(Self.status())
        // Срабатывание пришло на 0,4 секунды позже срока.
        s.clock.move(by: .milliseconds(1_400))
        s.clock.fire(at: opened.advanced(by: .seconds(1)))
        #expect(s.session.snapshot?.metrics != nil)
        #expect(s.clock.pendingDeadlines == [opened.advanced(by: .milliseconds(6_400))])
    }

    // MARK: - Регрессии целевого ревью US4 №2

    /// Замечание 1: внутри `menuWillOpen` интерфейс не меняется — об изменении
    /// он узнаёт после выхода из обратного вызова, текущим значением; после
    /// закрытия меню устаревший итог не публикуется.
    @Test func theInterfaceLearnsOfAChangeOnlyAfterTheCallbackAndNeverOfAStaleOne() {
        let s = Stand(deferred: true)
        s.inspector.setDefaultToken(.success(Self.replaced))
        s.setCPU(1)
        s.session.menuOpened(Self.status())
        #expect(s.session.snapshot?.reading == .notOwned)
        #expect(s.published.isEmpty)
        s.runDeliveries()
        #expect(s.published == [MetricsSnapshot(instance: Self.marker, reading: .notOwned)])

        // Изменение, доставка которого ещё не выполнена, и закрытие меню.
        s.inspector.setDefaultToken(.success(Self.token))
        s.session.statusChanged(Self.status(marker: "6F1B2C3D-0000-4000-8000-00000000E003"))
        s.session.menuClosed()
        s.runDeliveries()
        #expect(s.published.dropFirst().allSatisfy { $0 == nil })
    }

    /// Замечание 2: временная ошибка чтения при подтверждённой принадлежности —
    /// исходный замер сохраняется, первое значение — на второй секунде.
    @Test func aTemporaryReadingFailureKeepsTheBaseSample() {
        let s = Stand()
        s.setCPU(1)
        s.session.menuOpened(Self.status())
        s.reader.setUsage(nil, forPID: Self.pid)
        s.clock.advance(by: .seconds(1))
        #expect(s.session.snapshot == nil)
        s.setCPU(2)
        s.clock.advance(by: .seconds(1))
        #expect(abs((s.cpu ?? 0) - 50) < 0.001)
    }

    /// Замечание 2: после значений временная ошибка сбрасывает показанные цифры,
    /// а следующий замер считается от сохранённого исходного.
    @Test func aTemporaryFailureAfterValuesResetsTheShownFiguresButKeepsTheBase() {
        let s = Stand()
        s.setCPU(0)
        s.session.menuOpened(Self.status())
        s.setCPU(1)
        s.clock.advance(by: .seconds(1))
        s.reader.setUsage(nil, forPID: Self.pid)
        s.clock.advance(by: .seconds(5))
        #expect(s.session.snapshot?.reading == .unavailable)
        // Следующий замер через 5 секунд — от исходного замера на первой секунде: 10 секунд, 5 секунд работы.
        s.setCPU(6)
        s.clock.advance(by: .seconds(5))
        #expect(abs((s.cpu ?? 0) - 50) < 0.001)
    }

    /// Защитный: принадлежность не подтверждена — исходный замер не сохраняется.
    @Test func anUnconfirmedOwnershipDropsTheBaseSample() {
        let s = Stand()
        s.setCPU(1)
        s.session.menuOpened(Self.status())
        s.inspector.setDefaultToken(.failure(.unavailable(systemErrorCode: nil)))
        s.clock.advance(by: .seconds(1))
        s.inspector.setDefaultToken(.success(Self.token))
        s.setCPU(2)
        s.clock.advance(by: .seconds(1))
        #expect(s.session.snapshot == nil)
    }

    /// Замечание 3: первое значение не получено — повтор через секунду, а не через 5.
    @Test func aFailedFirstReadingIsRetriedAfterOneSecond() {
        let s = Stand()
        let opened = s.clock.now()
        s.reader.setUsage(nil, forPID: Self.pid)
        s.session.menuOpened(Self.status())
        s.clock.advance(by: .seconds(1))
        #expect(s.clock.pendingDeadlines == [opened.advanced(by: .seconds(2))])
        s.setCPU(1)
        s.clock.advance(by: .seconds(1))
        s.setCPU(1.5)
        s.clock.advance(by: .seconds(1))
        #expect(abs((s.cpu ?? 0) - 50) < 0.001)
    }
}
