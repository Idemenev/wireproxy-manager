import Foundation
import Synchronization
import TestSupport
import WireproxyCore

/// Стенд тестов планировщика проверок: подставные часы, проба и хранилище логов.
final class SchedulerHarness: Sendable {
    static let checkURL = URL(string: "https://www.gstatic.com/generate_204")!
    static let httpPort: UInt16 = 18088
    static let socksPort: UInt16 = 11080
    static let credentials = ProxyCredentials(username: "wpm-test-user", password: "wpm-test-password")
    static let http = ProxyEndpoint(kind: .http, host: "127.0.0.1", port: httpPort, credentials: .none, credentialVariables: nil)
    static let socks = ProxyEndpoint(
        kind: .socks5, host: "127.0.0.1", port: socksPort, credentials: .present(credentials),
        credentialVariables: ProxyCredentialVariables(username: "WPM_SOCKS5_USERNAME", password: "WPM_SOCKS5_PASSWORD"))
    /// Прокси восстановленного процесса, учётные данные которого получить не удалось.
    static let unrecovered = ProxyEndpoint(
        kind: .socks5, host: "127.0.0.1", port: socksPort, credentials: .notRecovered,
        credentialVariables: ProxyCredentialVariables(username: "WPM_SOCKS5_USERNAME", password: "WPM_SOCKS5_PASSWORD"))
    static let timedOut = ProbeOutcome.failure(reason: .timedOut, systemErrorCode: nil)
    /// Отказ соединения: код ошибки POSIX `ECONNREFUSED`.
    static let refused = ProbeOutcome.failure(reason: .connectionFailed, systemErrorCode: 61)

    static let marker = "6F1B2C3D-0000-4000-8000-00000000B001"

    /// Состояние супервизора с процессом экземпляра `marker` и этими прокси.
    static func status(
        _ process: ProcessState, marker: String = SchedulerHarness.marker,
        endpoints: [ProxyEndpoint] = [SchedulerHarness.http, SchedulerHarness.socks], origin: ManagedProcess.Origin = .launched,
        notice: OperationNotice? = nil, preparingRestart: Bool = false
    ) -> SupervisorStatus {
        let record = InstanceRecord.launching(
            bootSessionUUID: "TEST-BOOT-SESSION", launchMarker: marker, executablePath: "/Users/tester/awg-wireproxy/build/wireproxy",
            listeners: [], proxies: []
        ).running(pid: 4242, pidVersion: 215_414, processStartTime: ProcessStartTime(seconds: 1_796_040_001, microseconds: 0))
        let managed = ManagedProcess(
            identity: record, token: nil, origin: origin, startedAt: Date(timeIntervalSince1970: 1_796_040_001), listeners: [],
            proxies: endpoints, output: .receiving)
        let hasProcess = process == .running || process == .stopping
        return SupervisorStatus(process: process, notice: notice, isPreparingRestart: preparingRestart, managed: hasProcess ? managed : nil)
    }

    /// Опубликованные планировщиком состояния.
    final class Publications: Sendable {
        private let values = Mutex<[ConnectivitySnapshot]>([])
        func add(_ value: ConnectivitySnapshot) { values.withLock { $0.append(value) } }
        var all: [[ProxyConnectivity]] { values.withLock { $0.map(\.proxies) } }
        /// Публикации вместе с экземпляром и периодом работы.
        var snapshots: [ConnectivitySnapshot] { values.withLock { $0 } }
    }

    /// Точки исполнения планировщика: счёт отработанных событий — таймеров и
    /// ответов пробы — и действие теста в заданной точке.
    final class Points: Sendable {
        private struct State {
            var handled = 0
            var action: (@Sendable (CheckPoint) -> Void)?
        }

        private let state = Mutex(State())

        var handled: Int { state.withLock { $0.handled } }

        /// Действие вызывается в каждой точке, вне блокировок.
        func onPoint(_ action: (@Sendable (CheckPoint) -> Void)?) { state.withLock { $0.action = action } }

        func reached(_ point: CheckPoint) {
            let action = state.withLock { state -> (@Sendable (CheckPoint) -> Void)? in
                if point == .handled { state.handled += 1 }
                return state.action
            }
            action?(point)
        }

        /// Ждёт, пока планировщик не отработает `count` событий; не дольше трёх секунд.
        func handles(_ count: Int) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(3)
            while handled < count, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(1)) }
            return handled >= count
        }
    }

    let probe = FakeConnectivityProbe()
    let clock = FakeClock()
    let log = FakeLogStore()
    let publications = Publications()
    let points = Points()
    let scheduler: CheckScheduler
    let start: MonotonicInstant
    let startWall: Date

    /// `queuedLog` — записи приложения через очередь, как в приложении (`QueuedLogStore`).
    init(checkURL: URL = SchedulerHarness.checkURL, logStore: (any LogStore)? = nil, queuedLog: Bool = false) {
        let publications = publications
        let points = points
        scheduler = CheckScheduler(
            probe: probe, clock: clock, logStore: logStore ?? (queuedLog ? QueuedLogStore(log) : log), checkURL: checkURL,
            onChange: { publications.add($0) },
            observing: { points.reached($0) })
        start = clock.now()
        startWall = clock.wallTime()
    }

    var states: [ConnectivityState] {
        get async { await scheduler.proxies.map(\.state) }
    }

    /// Календарное время через `seconds` от начала теста.
    func wall(_ seconds: Double) -> Date { startWall.addingTimeInterval(seconds) }

    /// Сколько секунд прошло от начала теста.
    var elapsed: Double { Double(start.duration(to: clock.now()).wholeNanoseconds) / 1_000_000_000 }

    var logTexts: [String] { log.allRecords.map { String(decoding: $0.text, as: UTF8.self) } }

    func eventually(_ timeout: Duration = .seconds(3), _ condition: @Sendable () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return await condition()
    }

    /// Ждёт, пока незавершённых запросов пробы не станет `count`.
    func pending(_ count: Int) async -> Bool {
        await eventually { self.probe.pendingRequests.count == count && self.probe.answerableCount == count }
    }

    /// Обработал ли планировщик всё, что ему уже подано: каждый сработавший
    /// таймер и каждый ответ пробы приходят к нему отдельной задачей.
    var isQuiet: Bool { points.handled == clock.firedCount + probe.answeredCount }

    /// Ждёт, пока планировщик не обработает все поданные события, — по счёту
    /// событий, а не по времени, — и проверяет, что запросов идёт ровно `count`.
    func settles(pending count: Int) async -> Bool {
        guard await eventually(.seconds(3), { self.isQuiet }) else { return false }
        return probe.pendingRequests.count == count
    }

    func reaches(_ expected: [ConnectivityState]) async -> Bool {
        await eventually { await self.states == expected }
    }

    /// Сдвигает подставные часы.
    func advance(_ duration: Duration) { clock.advance(by: duration) }

    /// Завершает идущий запрос к прокси.
    @discardableResult
    func complete(_ port: UInt16, _ outcome: ProbeOutcome) -> Bool { probe.complete(proxyPort: port, with: outcome) }

    /// Завершает запросы ко всем проверяемым прокси одним итогом.
    func completeBoth(_ outcome: ProbeOutcome) {
        complete(Self.httpPort, outcome)
        complete(Self.socksPort, outcome)
    }

    /// Запущенный процесс с двумя прокси: первая стартовая проверка идёт.
    func startProcess(_ endpoints: [ProxyEndpoint] = [SchedulerHarness.http, SchedulerHarness.socks]) async -> Bool {
        await scheduler.processStarted(endpoints)
        return await pending(endpoints.filter { $0.credentials != .notRecovered }.count)
    }

    /// Процесс работает, первая проверка успешна.
    func startAvailable() async -> Bool {
        guard await startProcess() else { return false }
        completeBoth(.success)
        return await reaches([.available(at: wall(0)), .available(at: wall(0))])
    }
}
