import Foundation
import Testing
import WireproxyCore

/// Модель меню (contracts/ui.md; FR-003, FR-011, FR-016 — FR-019, FR-037).
@Suite struct MenuModelTests {
    static func status(
        _ process: ProcessState, notice: OperationNotice? = nil, preparingRestart: Bool = false
    ) -> SupervisorStatus {
        SupervisorStatus(process: process, notice: notice, isPreparingRestart: preparingRestart, managed: nil)
    }

    /// Прокси с адресами по порядку и этими состояниями соединения.
    static func proxies(_ states: [ConnectivityState]) -> [ProxyConnectivity] {
        states.enumerated().map { index, state in
            ProxyConnectivity(kind: index == 0 ? .http : .socks5, host: "127.0.0.1", port: index == 0 ? 18088 : 11080, state: state)
        }
    }

    static func commands(_ process: ProcessState, hasPaths: Bool = true, proxies: [ConnectivityState] = []) -> MenuModel.Commands {
        MenuModel(status: status(process), hasPaths: hasPaths, connectivity: ConnectivitySnapshot(proxies: Self.proxies(proxies))).commands
    }

    /// Доступные команды процесса: Start, Stop, Restart.
    static func processCommands(_ commands: MenuModel.Commands) -> [Bool] { [commands.start, commands.stop, commands.restart] }

    @Test(arguments: [
        (ProcessState.stopped, [true, false, false]),
        (.starting, [false, false, false]),
        (.running, [false, true, true]),
        (.stopping, [false, false, false]),
        (.failed(.exitCode(1)), [true, false, false]),
        (.failed(.signal(9)), [true, false, false]),
        (.failed(.unknown), [true, false, false]),
        (.failed(.launchError), [true, false, false]),
    ])
    func commandsFollowTheAvailabilityTable(process: ProcessState, expected: [Bool]) {
        let commands = Self.commands(process)
        #expect(Self.processCommands(commands) == expected)
        // View Logs, Settings… и Quit доступны в любом состоянии, включая переходные (US1-46).
        #expect(commands.viewLogs && commands.settings && commands.quit)
    }

    @Test func checkNowIsAvailableOnlyWhenRunningWithACheckableProxy() {
        let time = Date(timeIntervalSince1970: 1_796_040_000)
        #expect(Self.commands(.running, proxies: [.available(at: time)]).checkNow)
        #expect(Self.commands(.running, proxies: [.checkUnavailable, .checking]).checkNow)
        // Все прокси — `Check unavailable`, либо прокси нет: команда недоступна.
        #expect(!Self.commands(.running, proxies: [.checkUnavailable, .checkUnavailable]).checkNow)
        #expect(!Self.commands(.running, proxies: []).checkNow)
        for process in [ProcessState.stopped, .starting, .stopping, .failed(.unknown)] {
            #expect(!Self.commands(process, proxies: [.available(at: time)]).checkNow)
        }
    }

    @Test func commandsOfTheProcessAreUnavailableWhileTheRestartIsBeingPrepared() {
        // Надпись состояния остаётся `Running` (FR-011).
        let model = MenuModel(
            status: Self.status(.running, preparingRestart: true), hasPaths: true,
            connectivity: ConnectivitySnapshot(proxies: Self.proxies([.available(at: Date(timeIntervalSince1970: 0))])))
        #expect(model.statusLine == "Process: Running")
        #expect(Self.processCommands(model.commands) == [false, false, false])
        #expect(!model.commands.checkNow)
        #expect(model.commands.viewLogs && model.commands.settings && model.commands.quit)
    }

    @Test func startIsUnavailableUntilThePathsAreSet() {
        for process in [ProcessState.stopped, .failed(.launchError)] {
            let model = MenuModel(status: Self.status(process), hasPaths: false)
            #expect(!model.commands.start)
            // Меню предлагает открыть настройки.
            #expect(model.hintLine == "Choose the wireproxy binary and configuration file in Settings…")
            #expect(model.commands.settings)
        }
        #expect(MenuModel(status: Self.status(.stopped), hasPaths: true).hintLine == nil)
        // Работающий процесс от настроек не зависит: Stop и Restart доступны, подсказки нет.
        let running = MenuModel(status: Self.status(.running), hasPaths: false)
        #expect(running.commands.stop && running.commands.restart)
        #expect(running.hintLine == nil)
    }

    @Test(arguments: [
        (ProcessState.stopped, "Process: Stopped"),
        (.starting, "Process: Starting"),
        (.running, "Process: Running"),
        (.stopping, "Process: Stopping"),
        (.failed(.exitCode(3)), "Process: Failed (exit code: 3)"),
        (.failed(.exitCode(0)), "Process: Failed (exit code: 0)"),
        (.failed(.signal(15)), "Process: Failed (signal: 15)"),
        (.failed(.unknown), "Process: Failed (unknown reason)"),
        (.failed(.launchError), "Process: Failed (launch error)"),
    ])
    func statusLineShowsTheStateOfTheProcess(process: ProcessState, line: String) {
        let model = MenuModel(status: Self.status(process), hasPaths: true)
        #expect(model.statusLine == line)
        #expect(model.noticeLine == nil)
    }

    @Test func noticeOfAnOperationIsShownApartFromTheState() throws {
        let file = try #require(FilePath("/Users/tester/wireproxy/proxy.ini"))
        let address = try #require(IPAddress("127.0.0.1"))
        let endpoints = [SocketEndpoint(address: address, port: 8088), SocketEndpoint(address: address, port: 1080)]
        let refusal = DiagnosticMessage.configurationRefused(
            kind: .bindAddressNotAllowed,
            details: ConfigRefusalDetails(
                file: file, section: .socks5, key: .bindAddress,
                endpoint: SocketEndpoint(address: try #require(IPAddress("0.0.0.0")), port: 1080)))
        let cases: [(ProcessState, OperationNotice, String)] = [
            (.running, .stopFailed, "Stop failed"),
            (.stopped, .proxyAddressUnavailable(endpoints), "Proxy address unavailable: 127.0.0.1:8088, 127.0.0.1:1080"),
            (
                .stopped, .configurationRefused(refusal),
                "Configuration refused: BindAddress is not a loopback address. File: /Users/tester/wireproxy/proxy.ini. Section: [Socks5]. Key: BindAddress. Address: 0.0.0.0:1080."
            ),
            (
                .running,
                .configurationRefused(.configurationRejected(PreflightRejectionDetails(configFile: file, cause: .exitCode(1)))),
                "Configuration rejected by wireproxy. File: /Users/tester/wireproxy/proxy.ini. Exit code: 1."
            ),
            (.stopped, .configurationRefused(.configurationCheckTimedOut(configFile: file)), "Configuration check timed out. File: /Users/tester/wireproxy/proxy.ini."),
            (.stopped, .previousProcessUnverifiable, "Previous wireproxy process cannot be verified."),
        ]
        for (process, notice, text) in cases {
            let model = MenuModel(status: Self.status(process, notice: notice), hasPaths: true)
            // Состояние процесса показано своей строкой, сообщение — отдельной.
            #expect(model.statusLine == "Process: \(process.label)")
            #expect(model.noticeLine == text)
        }
    }

    @Test func iconFollowsTheStateOfTheProcess() {
        let time = Date(timeIntervalSince1970: 0)
        #expect(MenuModel(status: Self.status(.stopped), hasPaths: true).icon == .stopped)
        #expect(MenuModel(status: Self.status(.starting), hasPaths: true).icon == .stopped)
        #expect(MenuModel(status: Self.status(.failed(.exitCode(1))), hasPaths: true).icon == .failed)
        #expect(MenuModel(status: Self.status(.running), hasPaths: true, connectivity: ConnectivitySnapshot(proxies: Self.proxies([.available(at: time)]))).icon == .available)
        #expect(MenuModel(status: Self.status(.running), hasPaths: true, connectivity: ConnectivitySnapshot(proxies: Self.proxies([.checking]))).icon == .checking)
    }

    @Test func everyIconHasItsSymbolAndVoiceOverDescription() {
        // Таблица значков — specs/002-amnezia-icons/contracts/ui.md.
        let expected: [IconState: (IconGlyph, Bool, String)] = [
            .stopped: (.logo, true, "Wireproxy stopped"),
            .checking: (.symbol("circle.dotted"), false, "Wireproxy running, checking connection"),
            .available: (.logo, false, "Wireproxy running, connection available"),
            .unavailable: (.symbol("exclamationmark.triangle.fill"), false, "Wireproxy running, connection unavailable"),
            .checkUnavailable: (.symbol("questionmark.circle"), false, "Wireproxy running, connection check unavailable"),
            .failed: (.symbol("xmark.octagon.fill"), false, "Wireproxy failed"),
        ]
        for icon in IconState.allCases {
            #expect(icon.glyph == expected[icon]?.0)
            #expect(icon.isDimmed == expected[icon]?.1)
            #expect(icon.accessibilityDescription == expected[icon]?.2)
        }
        // Шесть различимых состояний: пара «вид значка, приглушение» у каждого своя.
        #expect(Set(IconState.allCases.map { [AnyHashable($0.glyph), AnyHashable($0.isDimmed)] }).count == 6)
    }

    // MARK: - Строки прокси (FR-023, FR-024, FR-073, US1-40)

    static let utc = TimeZone(identifier: "UTC")!
    /// 12:04 по UTC.
    static let checkedAt = Date(timeIntervalSince1970: 1_796_040_000 + 86_640)

    static func lines(_ proxies: [ProxyConnectivity], process: ProcessState = .running) -> [MenuModel.ProxyLine] {
        MenuModel(status: status(process), hasPaths: true, connectivity: ConnectivitySnapshot(proxies: proxies), timeZone: utc).proxyLines
    }

    @Test func proxyLinesShowTheAddressesOfTheRunningConfigurationWithStateTimeAndReason() {
        // Адреса — фактические адреса рабочей конфигурации, а не 8088 и 1080 (US1-40).
        let lines = Self.lines([
            ProxyConnectivity(kind: .http, host: "127.0.0.1", port: 28088, state: .available(at: Self.checkedAt)),
            ProxyConnectivity(kind: .socks5, host: "127.0.0.1", port: 21080, state: .unavailable(reason: .timedOut, at: Self.checkedAt)),
        ])

        #expect(lines == [
            MenuModel.ProxyLine(text: "HTTP 127.0.0.1:28088  Available · 12:04", detail: nil),
            // Какой именно прокси недоступен и почему (US2-6, FR-024).
            MenuModel.ProxyLine(text: "SOCKS5 127.0.0.1:21080  Unavailable · 12:04", detail: "Connection timed out"),
        ])
    }

    @Test(arguments: [
        (CheckFailureReason.connectionFailed, "Connection failed"), (.timedOut, "Connection timed out"),
        (.unexpectedResponse, "Unexpected response"), (.tlsError, "TLS error"),
    ])
    func reasonOfAFailedCheckIsOneOfTheFourMessages(reason: CheckFailureReason, text: String) {
        let lines = Self.lines([ProxyConnectivity(kind: .http, host: "127.0.0.1", port: 18088, state: .unavailable(reason: reason, at: Self.checkedAt))])
        #expect(lines.map(\.detail) == [text])
    }

    @Test func proxyWithoutAResultShowsCheckingWithoutATime() {
        let lines = Self.lines([ProxyConnectivity(kind: .http, host: "::1", port: 18088, state: .checking)])
        // Адрес IPv6 — в квадратных скобках.
        #expect(lines == [MenuModel.ProxyLine(text: "HTTP [::1]:18088  Checking…", detail: nil)])
    }

    @Test func proxyThatCannotBeCheckedShowsTheExplanationWithoutTimeAndReason() {
        let lines = Self.lines([
            ProxyConnectivity(kind: .http, host: "127.0.0.1", port: 18088, state: .available(at: Self.checkedAt)),
            ProxyConnectivity(kind: .socks5, host: "127.0.0.1", port: 11080, state: .checkUnavailable),
        ])

        #expect(lines.last == MenuModel.ProxyLine(
            text: "SOCKS5 127.0.0.1:11080  Check unavailable",
            detail: "Proxy credentials could not be recovered. Restart wireproxy to resume connection checks."))
        #expect(lines.first?.detail == nil)
    }

    @Test(arguments: [ProcessState.stopped, .starting, .stopping, .failed(.exitCode(1)), .running])
    func withoutProxiesTheConnectionIsShownAsNotChecked(process: ProcessState) {
        // Процесс не работает либо его прокси не известны: проверок нет (US2-5).
        #expect(Self.lines([], process: process) == [MenuModel.ProxyLine(text: "Connection: Not checked", detail: nil)])
    }

    @Test func checkNowFollowsTheThreeCasesOfTheContract() {
        let time = Self.checkedAt
        // Все проверяемые; часть — `Check unavailable`; все — `Check unavailable` (contracts/ui.md).
        #expect(Self.commands(.running, proxies: [.available(at: time), .unavailable(reason: .tlsError, at: time)]).checkNow)
        #expect(Self.commands(.running, proxies: [.checkUnavailable, .available(at: time)]).checkNow)
        #expect(!Self.commands(.running, proxies: [.checkUnavailable, .checkUnavailable]).checkNow)
        // Во время подготовки перезапуска команда недоступна, как и остальные (FR-011).
        let preparing = MenuModel(status: Self.status(.running, preparingRestart: true), hasPaths: true, connectivity: ConnectivitySnapshot(proxies: Self.proxies([.available(at: time)])))
        #expect(!preparing.commands.checkNow)
    }

    @Test func iconFollowsTheStatesOfTheProxies() {
        let time = Self.checkedAt
        func icon(_ states: [ConnectivityState]) -> IconState {
            MenuModel(status: Self.status(.running), hasPaths: true, connectivity: ConnectivitySnapshot(proxies: Self.proxies(states))).icon
        }
        #expect(icon([.checkUnavailable, .unavailable(reason: .timedOut, at: time)]) == .unavailable)
        #expect(icon([.checkUnavailable, .checking]) == .checking)
        #expect(icon([.checkUnavailable, .available(at: time)]) == .checkUnavailable)
        #expect(icon([.checkUnavailable, .checkUnavailable]) == .checkUnavailable)
    }

    // MARK: - Строки, значок и Check Now — об одном экземпляре (FR-003, FR-011, FR-023)

    typealias Harness = SchedulerHarness
    static let other = "6F1B2C3D-0000-4000-8000-00000000B002"

    /// Состояния текущего экземпляра, какими их опубликовал бы планировщик.
    static func snapshot(_ states: [ConnectivityState], instance: String? = Harness.marker) -> ConnectivitySnapshot {
        ConnectivitySnapshot(instance: instance, proxies: proxies(states))
    }

    static func texts(_ model: MenuModel) -> [String] { model.proxyLines.map(\.text) }

    @Test func runningProcessWithoutPublishedStatesShowsCheckingForItsOwnProxies() {
        // Состояние процесса пришло раньше, чем планировщик опубликовал состояния соединения.
        let model = MenuModel(status: Harness.status(.running), hasPaths: true, timeZone: Self.utc)

        #expect(Self.texts(model) == ["HTTP 127.0.0.1:18088  Checking…", "SOCKS5 127.0.0.1:11080  Checking…"])
        #expect(model.icon == .checking)
        #expect(model.commands.checkNow)
    }

    @Test func statesOfAnotherInstanceAreNotShownForTheRunningProcess() {
        // Экземпляр сменился, а опубликованные состояния — ещё прежнего.
        let stale = Self.snapshot([.available(at: Self.checkedAt), .unavailable(reason: .timedOut, at: Self.checkedAt)], instance: Self.other)
        let model = MenuModel(status: Harness.status(.running), hasPaths: true, connectivity: stale, timeZone: Self.utc)

        #expect(Self.texts(model) == ["HTTP 127.0.0.1:18088  Checking…", "SOCKS5 127.0.0.1:11080  Checking…"])
        #expect(model.proxyLines.allSatisfy { $0.detail == nil })
        #expect(model.icon == .checking)
        #expect(model.commands.checkNow)
    }

    @Test func proxyWithoutRecoveredCredentialsIsShownAsCheckUnavailableFromTheStart() {
        let status = Harness.status(.running, endpoints: [Harness.unrecovered], origin: .adopted)
        let model = MenuModel(status: status, hasPaths: true, timeZone: Self.utc)

        #expect(Self.texts(model) == ["SOCKS5 127.0.0.1:11080  Check unavailable"])
        #expect(model.proxyLines.first?.detail == MenuModel.checkUnavailableExplanation)
        #expect(model.icon == .checkUnavailable)
        // Проверять нечего: Check Now недоступна (FR-011).
        #expect(!model.commands.checkNow)
    }

    @Test(arguments: [ProcessState.stopped, .starting, .stopping, .failed(.signal(9))])
    func statesLeftFromAProcessThatIsNotRunningAreNotShown(process: ProcessState) {
        // Процесс уже не работает, а планировщик ещё не убрал его состояния.
        let stale = Self.snapshot([.available(at: Self.checkedAt), .available(at: Self.checkedAt)])
        let model = MenuModel(status: Harness.status(process), hasPaths: true, connectivity: stale, timeZone: Self.utc)

        #expect(Self.texts(model) == [MenuModel.notCheckedLine])
        #expect(model.icon == MenuModel(status: Harness.status(process), hasPaths: true).icon)
        #expect(model.icon != .available)
        #expect(!model.commands.checkNow)
    }

    @Test func statesOfTheRunningInstanceAreShownAsPublished() {
        let current = Self.snapshot([.available(at: Self.checkedAt), .unavailable(reason: .timedOut, at: Self.checkedAt)])
        let model = MenuModel(status: Harness.status(.running), hasPaths: true, connectivity: current, timeZone: Self.utc)

        #expect(Self.texts(model) == ["HTTP 127.0.0.1:18088  Available · 12:04", "SOCKS5 127.0.0.1:11080  Unavailable · 12:04"])
        #expect(model.proxyLines.last?.detail == "Connection timed out")
        #expect(model.icon == .unavailable)
        #expect(model.commands.checkNow)
    }

    // MARK: - Период работы: запоздавшая доставка (FR-023, FR-069)

    /// Снимок планировщика, опубликованный в периоде `period`.
    static func snapshot(_ states: [ConnectivityState], in period: RunningPeriod) -> ConnectivitySnapshot {
        ConnectivitySnapshot(instance: Harness.marker, period: period, proxies: proxies(states))
    }

    static func model(_ status: SupervisorStatus, _ shown: ShownConnectivity) -> MenuModel {
        MenuModel(status: status, hasPaths: true, connectivity: shown.snapshot, timeZone: utc)
    }

    @Test func resultFromBeforeAFailedStopIsNotShownWhenTheSameProcessReturns() {
        // Остановка не удалась: процесс вернулся в `Running` с тем же маркером, а
        // планировщик ещё не опубликовал сброс. Интерфейс получает состояния по порядку.
        let (running, stopping, returnedIn) = (RunningPeriod(), RunningPeriod(), RunningPeriod())
        var shown = ShownConnectivity()
        shown.statusChanged(in: running)
        shown.snapshotChanged(Self.snapshot([.available(at: Self.checkedAt), .available(at: Self.checkedAt)], in: running))
        #expect(shown.snapshot.proxies.count == 2)

        shown.statusChanged(in: stopping)
        #expect(shown.snapshot == ConnectivitySnapshot() && shown.received == ConnectivitySnapshot())
        let returned = Harness.status(.running, notice: .stopFailed)
        shown.statusChanged(in: returnedIn)

        // Результат, полученный до остановки, не возвращается: проверка идёт заново.
        let model = Self.model(returned, shown)
        #expect(Self.texts(model) == ["HTTP 127.0.0.1:18088  Checking…", "SOCKS5 127.0.0.1:11080  Checking…"])
        #expect(model.icon == .checking)
    }

    @Test func resultOfThePreviousPeriodDeliveredLateIsNeverShown() {
        // Результат прежнего периода дошёл до интерфейса после состояния `Stopping`,
        // а затем тот же экземпляр вернулся в `Running`: остановка не удалась.
        let (running, stopping, returnedIn) = (RunningPeriod(), RunningPeriod(), RunningPeriod())
        var shown = ShownConnectivity()
        shown.statusChanged(in: running)
        shown.statusChanged(in: stopping)
        shown.snapshotChanged(Self.snapshot([.available(at: Self.checkedAt), .available(at: Self.checkedAt)], in: running))

        #expect(Self.texts(Self.model(Harness.status(.stopping), shown)) == [MenuModel.notCheckedLine])
        shown.statusChanged(in: returnedIn)

        let model = Self.model(Harness.status(.running, notice: .stopFailed), shown)
        #expect(Self.texts(model) == ["HTTP 127.0.0.1:18088  Checking…", "SOCKS5 127.0.0.1:11080  Checking…"])
        #expect(model.icon == .checking)
        #expect(shown.received == ConnectivitySnapshot())
    }

    @Test func snapshotOfTheNewPeriodThatArrivesBeforeItsStatusIsNotLost() {
        // Планировщик опубликовал результат нового периода раньше, чем до интерфейса дошло состояние процесса.
        let (stopped, running) = (RunningPeriod(), RunningPeriod())
        var shown = ShownConnectivity()
        shown.statusChanged(in: stopped)
        let result = Self.snapshot([.available(at: Self.checkedAt), .unavailable(reason: .timedOut, at: Self.checkedAt)], in: running)
        shown.snapshotChanged(result)
        #expect(shown.snapshot == ConnectivitySnapshot())

        shown.statusChanged(in: running)

        #expect(shown.snapshot == result)
        #expect(Self.model(Harness.status(.running), shown).icon == .unavailable)
    }

    @Test func publicationsOfOnePeriodAreShownInTheOrderTheyArrive() {
        let period = RunningPeriod()
        var shown = ShownConnectivity()
        shown.statusChanged(in: period)
        shown.snapshotChanged(Self.snapshot([.checking, .checking], in: period))
        #expect(Self.model(Harness.status(.running), shown).icon == .checking)
        shown.snapshotChanged(Self.snapshot([.available(at: Self.checkedAt), .available(at: Self.checkedAt)], in: period))
        // Состояние процесса того же периода — подготовка перезапуска — снимок не сбрасывает.
        shown.statusChanged(in: period)

        #expect(Self.model(Harness.status(.running, preparingRestart: true), shown).icon == .available)
    }

    // MARK: - Строка показателей (FR-030, FR-032; contracts/ui.md)

    static func metrics(cpu: Double, footprint: UInt64, uptime: TimeInterval, instance: String = MetricsSessionTests.marker) -> MetricsSnapshot {
        MetricsSnapshot(instance: instance, reading: .values(ProcessMetrics(cpuPercent: cpu, physicalFootprint: footprint, uptime: uptime)))
    }

    @Test(arguments: [
        (0.44, UInt64(24_222_105), 45.4, "0.4%", "23.1 MB", "45s"),
        (99.96, 157_286_400, 725, "100.0%", "150.0 MB", "12m 05s"),
        (182.3, 1_073_741_824, 4_325, "182.3%", "1024.0 MB", "1h 12m 05s"),
        (0, 0, 93_784, "0.0%", "0.0 MB", "26h 03m 04s"),
    ])
    func theMetricsLineShowsValuesWithUnits(cpu: Double, footprint: UInt64, uptime: TimeInterval, cpuText: String, memory: String, time: String) throws {
        let model = MenuModel(
            status: MetricsSessionTests.status(), hasPaths: true, metrics: Self.metrics(cpu: cpu, footprint: footprint, uptime: uptime))
        let line = try #require(model.metricsLine)
        #expect([line.cpu, line.memory, line.uptime] == [cpuText, memory, time])
        #expect(line.accessibilityLabel == "CPU \(cpuText), Memory \(memory), Uptime \(time)")
    }

    @Test func beforeTheFirstValueTheLineShowsDashes() throws {
        // Значения нет либо оно от прежнего экземпляра.
        for metrics in [nil, Self.metrics(cpu: 1, footprint: 1, uptime: 1, instance: "6F1B2C3D-0000-4000-8000-00000000E009")] {
            let line = try #require(MenuModel(status: MetricsSessionTests.status(), hasPaths: true, metrics: metrics).metricsLine)
            #expect([line.cpu, line.memory, line.uptime] == ["—", "—", "—"])
            #expect(line.accessibilityLabel == "CPU —, Memory —, Uptime —")
        }
    }

    /// Регрессия первоначального ревью US4, замечание 2: принадлежность потеряна — строки нет;
    /// замер не удался — прочерки, а не прежние значения.
    @Test func aLostOwnershipHidesTheLineAndAFailedReadingShowsDashes() throws {
        let lost = MenuModel(
            status: MetricsSessionTests.status(), hasPaths: true,
            metrics: MetricsSnapshot(instance: MetricsSessionTests.marker, reading: .notOwned))
        #expect(lost.metricsLine == nil)
        let failed = try #require(
            MenuModel(
                status: MetricsSessionTests.status(), hasPaths: true,
                metrics: MetricsSnapshot(instance: MetricsSessionTests.marker, reading: .unavailable)
            ).metricsLine)
        #expect([failed.cpu, failed.memory, failed.uptime] == ["—", "—", "—"])
    }

    @Test(arguments: [ProcessState.stopped, .starting, .stopping, .failed(.exitCode(1)), .failed(.launchError)])
    func thereIsNoMetricsLineUnlessTheProcessRuns(process: ProcessState) {
        let model = MenuModel(
            status: MetricsSessionTests.status(process), hasPaths: true, metrics: Self.metrics(cpu: 1, footprint: 1, uptime: 1))
        #expect(model.metricsLine == nil)
    }

    @Test func thereIsNoMetricsLineForAProcessWithoutConfirmedOwnership() {
        let model = MenuModel(status: MetricsSessionTests.status(confirmed: false), hasPaths: true)
        #expect(model.metricsLine == nil)
    }
}
