import Foundation
import ProbeStubs
import Synchronization
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Проверка соединения на собранных вместе компонентах (TR-008, SC-004,
/// SC-014, SC-021): супервизор из системных адаптеров, заглушка
/// `FakeWireproxy` с прокси, заглушка целевого сервера, настоящая проба и
/// планировщик на подставных часах. Срок проверки сквозь планировщик и пробу
/// подтверждают отдельные тесты на системных часах — без подмены срока.
@Suite struct ConnectivityAcceptanceTests {
    static let user = "wpm-test-user"
    static let password = "wpm-test-socks-password"

    /// Поведение прокси заглушки.
    enum Behaviour: Sendable {
        case serving, silent, closed
    }

    final class Stand: Sendable {
        let base: AcceptanceStand
        let clock = FakeClock()
        let scheduler: CheckScheduler
        let target: TargetServer
        let httpPort: UInt16
        let socksPort: UInt16?
        let checkURL: URL
        let startWall: Date
        /// Планировщик, которому супервизор стенда сообщает состояние: той же связкой, что в приложении.
        private let followed = Followed()
        /// Публикации планировщика с моментом публикации по системным часам.
        let published = Published()

        /// `withSocks` — в конфигурации два прокси; у SOCKS5 есть имя и пароль.
        /// `onSystemClock` — планировщик на системных часах, проба получает его
        /// срок как есть: так проверяется срок сквозь планировщик и пробу.
        init(
            withSocks: Bool = true, http: Behaviour = .serving, socks: Behaviour = .serving, httpPassword: String? = nil,
            onSystemClock: Bool = false
        ) throws {
            let httpPort = try AcceptanceStand.freePort()
            let socksPort = withSocks ? try AcceptanceStand.freePort() : nil
            self.httpPort = httpPort
            self.socksPort = socksPort
            var services = "[http]\nBindAddress = 127.0.0.1:\(httpPort)\n"
            if let httpPassword { services += "Username = \(ConnectivityAcceptanceTests.user)\nPassword = \(httpPassword)\n" }
            if let socksPort {
                services += "\n[Socks5]\nBindAddress = 127.0.0.1:\(socksPort)\nUsername = \(ConnectivityAcceptanceTests.user)\n"
                    + "Password = \(ConnectivityAcceptanceTests.password)\n"
            }
            let followed = followed
            base = try AcceptanceStand(services: services) { status in followed.scheduler.withLock { $0 }?.supervisorStatusPublished(status) }
            target = try TargetServer(certificate: try TestCertificate.trusted.get())
            checkURL = URL(string: "https://localhost:\(target.port)/generate_204")!
            let tunnel = TunnelProbe(trust: .anchors([try TestCertificate.trusted.get().rootDER]))
            // Моменты подставных часов не лежат на шкале системных, и срок с них пробе
            // передать нельзя: на подставных часах срок пробы велик, и проверку
            // ограничивает только срок планировщика. На системных часах подмены нет.
            let probe: any ConnectivityProbe = onSystemClock ? tunnel : DistantDeadlineProbe(probe: tunnel)
            let published = published
            let scheduler = CheckScheduler(
                probe: probe, clock: onSystemClock ? SystemClock() : clock, logStore: base.log, checkURL: checkURL,
                onChange: { published.add($0) })
            self.scheduler = scheduler
            startWall = clock.wallTime()
            followed.scheduler.withLock { $0 = scheduler }

            func entry(_ kind: String, _ port: UInt16, _ behaviour: Behaviour, _ password: String?) -> String {
                var fields = [#""kind": "\#(kind)""#, #""address": "127.0.0.1:\#(port)""#]
                if let password { fields += [#""username": "\#(ConnectivityAcceptanceTests.user)""#, #""password": "\#(password)""#] }
                if behaviour == .silent { fields.append(#""silent": true"#) }
                if behaviour == .closed { fields.append(#""closed": true"#) }
                return "{\(fields.joined(separator: ", "))}"
            }
            var proxies = [entry("http", httpPort, http, httpPassword)]
            if let socksPort { proxies.append(entry("socks5", socksPort, socks, ConnectivityAcceptanceTests.password)) }
            try base.fake.writeControl(#"{"run": {"proxies": [\#(proxies.joined(separator: ", "))]}}"#)
        }

        deinit { followed.scheduler.withLock { $0 = nil } }

        var supervisor: Supervisor { base.supervisor }

        var states: [ConnectivityState] {
            get async { await scheduler.proxies.map(\.state) }
        }

        func wall(_ seconds: Double) -> Date { startWall.addingTimeInterval(seconds) }

        func eventually(_ timeout: Duration = .seconds(5), _ condition: @Sendable () async -> Bool) async -> Bool {
            await base.eventually(timeout, condition)
        }

        func isAvailable(_ state: ConnectivityState?) -> Bool {
            if case .available = state { true } else { false }
        }

        /// Ждёт, пока все проверяемые прокси не станут `Available`. Первая
        /// проверка может прийтись на момент, когда прокси заглушки ещё не
        /// слушает: тогда идут стартовые повторы, и тест двигает часы.
        func becomesAvailable() async -> Bool {
            for _ in 0..<12 {
                let done = await eventually(.milliseconds(700)) {
                    let states = await self.states
                    return !states.isEmpty && states.allSatisfy { self.isAvailable($0) || $0 == .checkUnavailable }
                }
                if done { return true }
                clock.advance(by: .milliseconds(500))
            }
            return false
        }

        /// Ждёт проверки, которая идёт и не завершается сама: прокси молчит. Первая
        /// проверка может прийтись на момент, когда прокси заглушки ещё не
        /// слушает, и кончиться отказом: тогда тест двигает часы до стартового повтора.
        func checkStaysInFlight() async -> Bool {
            for _ in 0..<12 {
                if await eventually(.milliseconds(400), { await self.scheduler.run != nil }) {
                    try? await Task.sleep(for: .milliseconds(60))
                    if await scheduler.run != nil { return true }
                }
                clock.advance(by: .milliseconds(500))
            }
            return false
        }

        /// Соединения, по которым прокси заглушки получил цель либо остался молчать.
        func proxyConnections() throws -> [FakeWireproxyInstallation.ProxyConnection] { try base.fake.connections() }

        func cleanUp() {
            followed.scheduler.withLock { $0 = nil }
            base.cleanUp()
        }
    }

    // MARK: - Оба прокси

    @Test func eachProxyOfTheConfigurationIsCheckedThroughItselfWithItsOwnCredentials() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        #expect(await stand.states.isEmpty)

        #expect(await stand.supervisor.start() == .accepted)

        // Сразу после запуска — `Checking…`, затем результат по каждому прокси (US2-1, US2-17).
        #expect(await stand.becomesAvailable())
        let proxies = await stand.scheduler.proxies
        // Показаны и проверяются адреса из конфигурации (US1-40).
        #expect(proxies.map(\.port) == [stand.httpPort, try #require(stand.socksPort)])
        #expect(proxies.map(\.kind) == [.http, .socks5])
        // Запрос к цели прошёл через каждый прокси; имя цели разрешал прокси.
        let tunnels = try stand.proxyConnections().filter { $0.outcome == "connected" }
        #expect(Set(tunnels.map(\.proxy)) == ["http", "socks5"])
        #expect(tunnels.allSatisfy { $0.target == "localhost" && $0.targetKind == "name" })
        // SOCKS5 получил свои имя и пароль, HTTP — никаких.
        #expect(tunnels.first { $0.proxy == "socks5" }?.password == Self.password)
        #expect(tunnels.first { $0.proxy == "http" }?.password == nil)
        // Цель принимала соединения только от заглушки прокси.
        let outgoing = Set(tunnels.compactMap(\.outgoingPort))
        #expect(!stand.target.connectionPorts.isEmpty && stand.target.connectionPorts.allSatisfy(outgoing.contains))

        // Stop: состояния соединения нет, проверок больше нет (US2-5).
        let checked = stand.target.connectionPorts.count
        _ = await stand.supervisor.stop()
        #expect(await stand.eventually { await stand.states.isEmpty })
        stand.clock.advance(by: .seconds(120))
        try await Task.sleep(for: .milliseconds(100))
        #expect(stand.target.connectionPorts.count == checked)
        #expect(stand.clock.pendingTimerCount == 0)
    }

    @Test func configurationWithOneProxyChecksOnlyIt() async throws {
        // В конфигурации только HTTP-прокси (US2-27).
        let stand = try Stand(withSocks: false)
        defer { stand.cleanUp() }
        _ = await stand.supervisor.start()

        #expect(await stand.becomesAvailable())
        #expect(await stand.scheduler.proxies.map(\.kind) == [.http])
        #expect(try stand.proxyConnections().allSatisfy { $0.proxy == "http" })
        // Значок отражает доступность соединения по этому одному прокси.
        let model = MenuModel(status: await stand.base.status, hasPaths: true, connectivity: await stand.scheduler.connectivity)
        #expect(model.icon == .available)
        #expect(model.proxyLines.count == 1)
        _ = await stand.supervisor.stop()
    }

    // MARK: - Пересечение проверок и срок

    @Test func checkNowJoinsTheAutomaticCheckAndBothSilentProxiesTimeOutTogether() async throws {
        // Оба прокси принимают соединение и молчат: стартовая проверка не завершается сама.
        let stand = try Stand(http: .silent, socks: .silent)
        defer { stand.cleanUp() }
        _ = await stand.supervisor.start()
        #expect(await stand.checkStaysInFlight())
        #expect(await stand.eventually { (try? stand.proxyConnections().filter { $0.outcome == "silent" }.count) == 2 })
        // Когда началась идущая проверка, по подставным часам.
        let startedAt = stand.clock.wallTime().timeIntervalSince(stand.startWall)

        // Ручная команда во время автоматической проверки: второй проверки нет (US2-18).
        stand.clock.advance(by: .seconds(2))
        #expect(await stand.scheduler.checkNow() == .accepted)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try stand.proxyConnections().filter { $0.outcome == "silent" }.count == 2)
        #expect(await stand.states == [.checking, .checking])

        // Срок — 5 секунд от начала проверки, а не от команды (US2-19, US2-29).
        stand.clock.advance(by: .milliseconds(2999))
        try await Task.sleep(for: .milliseconds(100))
        #expect(await stand.states == [.checking, .checking])
        stand.clock.advance(by: .milliseconds(1))
        let timedOut = ConnectivityState.unavailable(reason: .timedOut, at: stand.wall(startedAt + 5))
        #expect(await stand.eventually { await stand.states == [timedOut, timedOut] })
        // Состояние процесса — «Запущен»: значок «соединение недоступно» (US2-2).
        #expect(await stand.base.status.process == .running)
        #expect(MenuModel(status: await stand.base.status, hasPaths: true, connectivity: await stand.scheduler.connectivity).icon == .unavailable)
        // До цели не дошло ни одного соединения; о неудаче — две записи приложения (FR-052).
        #expect(stand.target.connectionPorts.isEmpty)
        #expect(stand.base.logTexts.filter { $0.contains("Connection timed out") }.count == 2)
        _ = await stand.supervisor.stop()
    }

    @Test func closedProxyIsUnavailableAndTheOtherOneStaysAvailable() async throws {
        // Локальный прокси не принимает соединения (US2-6, US2-8).
        let stand = try Stand(socks: .closed)
        defer { stand.cleanUp() }
        _ = await stand.supervisor.start()
        // Стартовое окно кончается: показан последний результат.
        for _ in 0..<25 {
            stand.clock.advance(by: .milliseconds(500))
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(await stand.eventually { await stand.isAvailable(stand.states.first) })

        let states = await stand.states
        guard case .unavailable(.connectionFailed, _) = try #require(states.last) else {
            Issue.record("SOCKS5 proxy is \(String(describing: states.last))")
            return
        }
        // К цели обращался только HTTP-прокси заглушки: напрямую приложение не ходило.
        let outgoing = Set(try stand.proxyConnections().compactMap(\.outgoingPort))
        #expect(stand.target.connectionPorts.allSatisfy(outgoing.contains))
        #expect(try stand.proxyConnections().allSatisfy { $0.proxy == "http" })
        let model = MenuModel(status: await stand.base.status, hasPaths: true, connectivity: await stand.scheduler.connectivity)
        #expect(model.icon == .unavailable)
        #expect(model.proxyLines.last?.detail == "Connection failed")
        _ = await stand.supervisor.stop()
    }

    // MARK: - Срок сквозь планировщик и пробу, на системных часах (FR-026, FR-068)

    @Test func checkNowOnASilentProxyTimesOutAtTheDeadlineOfTheCheckOnTheSystemClock() async throws {
        // Прокси принимает соединение и молчит. Планировщик — на системных часах,
        // проба получает его срок без подмены.
        let stand = try Stand(withSocks: false, http: .silent, onSystemClock: true)
        defer { stand.cleanUp() }
        _ = await stand.supervisor.start()
        // Идёт проверка, соединение которой прокси принял.
        #expect(await stand.eventually(.seconds(8)) {
            guard await stand.scheduler.run != nil else { return false }
            return (try? stand.proxyConnections().contains { $0.outcome == "silent" }) == true
        })

        // Check Now присоединяется к идущей проверке: срок — её, 5 секунд от начала (FR-068).
        #expect(await stand.scheduler.checkNow() == .accepted)
        let deadline = try #require(await stand.scheduler.run?.deadline)
        let connection = try #require(try stand.proxyConnections().last { $0.outcome == "silent" })

        // Результат опубликован не раньше срока и не позже чем через секунду после него.
        #expect(await stand.eventually(.seconds(8)) { stand.published.timedOutAt != nil })
        let publishedAt = try #require(stand.published.timedOutAt)
        #expect(publishedAt >= deadline, "published \(publishedAt.duration(to: deadline)) before the deadline")
        #expect(deadline.duration(to: publishedAt) < .seconds(1), "published \(deadline.duration(to: publishedAt)) after the deadline")
        // Процесс работает; до цели не дошло ни одного соединения; о неудаче — запись приложения (FR-052).
        #expect(await stand.base.status.process == .running)
        #expect(stand.target.connectionPorts.isEmpty)
        #expect(stand.base.logTexts.contains { $0.contains("Connection timed out") })
        // Соединение проверки фактически закрыто: прокси увидел конец потока.
        #expect(await stand.eventually(.seconds(2)) { stand.base.fake.closedClientPorts().contains(connection.clientPort) })
        _ = await stand.supervisor.stop()
    }

    @Test func checkSucceedsWithTheDeadlineOfTheSchedulerOnTheSystemClock() async throws {
        // Срок планировщика доходит до пробы на её же шкале: успешная проверка им не обрывается.
        let stand = try Stand(withSocks: false, onSystemClock: true)
        defer { stand.cleanUp() }
        _ = await stand.supervisor.start()
        #expect(await stand.eventually(.seconds(10)) { await stand.isAvailable(stand.states.first) })
        let first = await stand.states

        // Ручная проверка — новая, со своим сроком; результат обновлён.
        try await Task.sleep(for: .milliseconds(1100))
        #expect(await stand.scheduler.checkNow() == .accepted)
        #expect(await stand.eventually(.seconds(6)) {
            let states = await stand.states
            return stand.isAvailable(states.first) && states != first
        })
        #expect(try stand.proxyConnections().filter { $0.outcome == "connected" }.count >= 2)
        #expect(stand.base.logTexts.allSatisfy { !$0.contains("Connection timed out") })
        _ = await stand.supervisor.stop()
    }

    // MARK: - Сон и устаревшие результаты

    @Test func wakeWhileTheProcessIsStoppedStartsNothing() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }

        await stand.scheduler.systemDidWake()
        stand.clock.advance(by: .seconds(120))
        try await Task.sleep(for: .milliseconds(100))

        // Ни проверок, ни запросов, ни таймеров (US2-20).
        #expect(await stand.states.isEmpty)
        #expect(stand.clock.pendingTimerCount == 0)
        #expect(stand.target.connectionPorts.isEmpty)
        #expect(try stand.base.fake.journal().isEmpty)
    }

    @Test func resultsOfTheStoppedAndOfThePreviousInstanceAreDropped() async throws {
        let stand = try Stand(http: .silent, socks: .silent)
        defer { stand.cleanUp() }
        _ = await stand.supervisor.start()
        #expect(await stand.checkStaysInFlight())
        let first = await stand.scheduler.schedule.generation
        let recorded = stand.base.logTexts.count

        // Проверка идёт, процесс остановлен: результата нет, состояния нет (US2-22).
        _ = await stand.supervisor.stop()
        #expect(await stand.eventually { await stand.states.isEmpty })
        #expect(await stand.scheduler.run == nil)
        stand.clock.advance(by: .seconds(10))
        try await Task.sleep(for: .milliseconds(100))
        #expect(await stand.states.isEmpty)
        // Отменённая проверка записи в логе не оставила.
        #expect(stand.base.logTexts.count == recorded)

        // Перезапуск: проверка нового экземпляра идёт под новой меткой (US2-23).
        _ = await stand.supervisor.start()
        #expect(await stand.checkStaysInFlight())
        let second = await stand.scheduler.schedule.generation
        _ = await stand.supervisor.restart()
        #expect(await stand.checkStaysInFlight())
        let third = await stand.scheduler.schedule.generation
        #expect(first != second && second != third)
        #expect(await stand.states == [.checking, .checking])
        #expect(await stand.scheduler.run?.generation == third)
        _ = await stand.supervisor.stop()
    }

    @Test func changeOfTheCheckAddressChecksOnlyTheNewAddress() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        _ = await stand.supervisor.start()
        #expect(await stand.becomesAvailable())
        let other = try TargetServer(certificate: try TestCertificate.trusted.get(), response: .status(200))
        let before = stand.target.connectionPorts.count

        // Адрес пользователя отвечает 200: успешен любой код 2xx (US2-7, US2-11, US2-24).
        await stand.scheduler.checkURLChanged(try #require(URL(string: "https://localhost:\(other.port)/status")))

        #expect(await stand.states == [.checking, .checking])
        #expect(await stand.becomesAvailable())
        #expect(other.requests.map(\.target) == ["/status", "/status"])
        // К прежнему адресу запросов больше нет.
        #expect(stand.target.connectionPorts.count == before)
        _ = await stand.supervisor.stop()
    }

    // MARK: - Процесс, взятый под управление (R-08, FR-073)

    /// Приложение после сбоя: второй супервизор над тем же каталогом берёт
    /// работающий процесс под управление; планировщик следует за ним.
    static func relaunch(_ stand: Stand) async -> Supervisor {
        let relaunched = SystemSupervisor.make(
            directory: stand.base.directory, settings: stand.base.settings, logStore: stand.base.log,
            onChange: { status in stand.scheduler.supervisorStatusPublished(status) })
        // Прежний сеанс приложения «завершился»: его планировщик забывает экземпляр.
        await stand.scheduler.processStopped()
        await relaunched.recover()
        return relaunched
    }

    /// Запись экземпляра называет переменную, которой у процесса нет.
    static func breakVariable(_ name: String, _ stand: Stand) throws {
        let text = try String(contentsOf: stand.base.recordURL, encoding: .utf8)
        try #require(text.contains(name + "_1"))
        try AcceptanceStand.write(text.replacingOccurrences(of: name + "_1", with: name + "_2"), to: stand.base.recordURL)
    }

    @Test func adoptedProcessIsCheckedWithTheCredentialsFromItsOwnEnvironment() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        _ = await stand.supervisor.start()
        #expect(await stand.becomesAvailable())
        // После запуска пароль в файле конфигурации изменён.
        let config = try String(contentsOf: stand.base.configURL, encoding: .utf8)
        try AcceptanceStand.write(config.replacingOccurrences(of: Self.password, with: "wpm-test-new-password"), to: stand.base.configURL)
        let known = try stand.proxyConnections().count

        let relaunched = await Self.relaunch(stand)

        // Проверка восстановленного процесса успешна; новый пароль не предъявлялся ни разу.
        #expect(await relaunched.status.process == .running)
        #expect(await stand.becomesAvailable())
        let later = Array(try stand.proxyConnections().dropFirst(known))
        #expect(later.contains { $0.proxy == "socks5" && $0.password == Self.password && $0.outcome == "connected" })
        #expect(try stand.proxyConnections().allSatisfy { $0.password != "wpm-test-new-password" })
        _ = await relaunched.stop()
    }

    @Test func proxyWithUnrecoveredCredentialsIsLeftOutWhileTheOtherIsChecked() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        _ = await stand.supervisor.start()
        #expect(await stand.becomesAvailable())
        try Self.breakVariable("WIREPROXY_MANAGER_SOCKS5_PASSWORD", stand)
        let known = try stand.proxyConnections().count

        let relaunched = await Self.relaunch(stand)

        // Процесс взят под управление: `Running`; SOCKS5 — `Check unavailable`, HTTP проверяется.
        #expect(await relaunched.status.process == .running)
        #expect(await stand.becomesAvailable())
        #expect(await stand.states.last == .checkUnavailable)
        var model = MenuModel(status: await relaunched.status, hasPaths: true, connectivity: await stand.scheduler.connectivity)
        // Второй прокси доступен: значок «проверка недоступна» (US2-33, US2-39).
        #expect(model.icon == .checkUnavailable)
        #expect(model.commands.checkNow)
        #expect(model.proxyLines.last?.detail == MenuModel.checkUnavailableExplanation)

        // Выход из сна (US2-34), смена адреса (US2-35), периодическая проверка (US2-36), Check Now (US2-38).
        await stand.scheduler.systemDidWake()
        #expect(await stand.states == [.checking, .checkUnavailable])
        model = MenuModel(status: await relaunched.status, hasPaths: true, connectivity: await stand.scheduler.connectivity)
        #expect(model.icon == .checking)
        stand.clock.advance(by: .seconds(5))
        #expect(await stand.becomesAvailable())
        let other = try TargetServer(certificate: try TestCertificate.trusted.get())
        await stand.scheduler.checkURLChanged(try #require(URL(string: "https://localhost:\(other.port)/generate_204")))
        #expect(await stand.states == [.checking, .checkUnavailable])
        #expect(await stand.becomesAvailable())
        stand.clock.advance(by: .seconds(60))
        #expect(await stand.eventually { other.requests.count == 2 })
        #expect(await stand.eventually { await stand.scheduler.run == nil })
        #expect(await stand.scheduler.checkNow() == .accepted)
        #expect(await stand.eventually { other.requests.count == 3 })
        #expect(await stand.eventually { await stand.scheduler.run == nil })
        #expect(await stand.states.last == .checkUnavailable)

        // К SOCKS5-прокси после взятия под управление запросов не было; записи о его неудаче нет,
        // а пояснение о невосстановленных учётных данных записано один раз (история 3).
        #expect(Array(try stand.proxyConnections().dropFirst(known)).allSatisfy { $0.proxy == "http" })
        let socks = stand.base.logTexts.filter { $0.contains("SOCKS5 proxy") }
        #expect(socks.count == 1)
        #expect(socks.allSatisfy { $0.hasSuffix(": Proxy credentials could not be recovered. Restart wireproxy to resume connection checks.") })

        // Restart по команде пользователя: проверки прокси возобновляются.
        #expect(await relaunched.restart() == .accepted)
        #expect(await relaunched.status.process == .running)
        #expect(await stand.becomesAvailable())
        #expect(await stand.states.allSatisfy { stand.isAvailable($0) })
        _ = await relaunched.stop()
    }

    @Test func whenNoProxyCanBeCheckedNoRequestIsMade() async throws {
        // У обоих прокси есть пароль, и обе переменные записи у процесса отсутствуют (US2-37).
        let stand = try Stand(httpPassword: "wpm-test-http-password")
        defer { stand.cleanUp() }
        _ = await stand.supervisor.start()
        #expect(await stand.becomesAvailable())
        try Self.breakVariable("WIREPROXY_MANAGER_SOCKS5_PASSWORD", stand)
        try Self.breakVariable("WIREPROXY_MANAGER_HTTP_PASSWORD", stand)
        let known = try stand.proxyConnections().count
        let requests = stand.target.connectionPorts.count

        let relaunched = await Self.relaunch(stand)
        #expect(await stand.eventually { await stand.states == [.checkUnavailable, .checkUnavailable] })

        stand.clock.advance(by: .seconds(600))
        await stand.scheduler.systemDidWake()
        stand.clock.advance(by: .seconds(10))
        await stand.scheduler.checkURLChanged(try #require(URL(string: "https://localhost:\(stand.target.port)/other")))
        stand.clock.advance(by: .seconds(120))
        try await Task.sleep(for: .milliseconds(150))

        #expect(await stand.states == [.checkUnavailable, .checkUnavailable])
        #expect(try stand.proxyConnections().count == known)
        #expect(stand.target.connectionPorts.count == requests)
        #expect(stand.clock.pendingTimerCount == 0)
        // Процесс «Запущен»; Check Now недоступна; значок — «проверка недоступна», а не «недоступно».
        let model = MenuModel(status: await relaunched.status, hasPaths: true, connectivity: await stand.scheduler.connectivity)
        #expect(await relaunched.status.process == .running)
        #expect(!model.commands.checkNow)
        #expect(await stand.scheduler.checkNow() == .rejected)
        #expect(model.icon == .checkUnavailable)
        _ = await relaunched.stop()
    }
}

/// Проба стенда: планировщик стенда работает на подставных часах, а запрос
/// идёт по настоящей сети. Срок, заданный на подставной шкале, заменяется
/// далёким сроком на шкале системных часов: проверку ограничивает только
/// срок планировщика.
struct DistantDeadlineProbe: ConnectivityProbe {
    let probe: TunnelProbe

    func check(_ request: ProbeRequest, permit: CheckPermit) async -> ProbeOutcome {
        var request = request
        request.deadline = SystemClock().now().advanced(by: .seconds(120))
        // По той же причине чтение подставных часов, которое допуск передаёт
        // пробе для сверки срока, ей не передаётся: срок она сверяет по своим.
        let admitted = CheckPermit { start in permit.admit { _ in start(nil) } }
        return await probe.check(request, permit: admitted)
    }
}

/// Публикации планировщика стенда: когда впервые опубликован тайм-аут, по системным часам.
final class Published: Sendable {
    private let firstTimeOut = Mutex<MonotonicInstant?>(nil)

    func add(_ snapshot: ConnectivitySnapshot) {
        let isTimedOut = snapshot.proxies.contains {
            if case .unavailable(.timedOut, _) = $0.state { true } else { false }
        }
        guard isTimedOut else { return }
        let now = SystemClock().now()
        firstTimeOut.withLock { if $0 == nil { $0 = now } }
    }

    var timedOutAt: MonotonicInstant? { firstTimeOut.withLock { $0 } }
}

/// Планировщик, за которым следует супервизор стенда; задаётся после создания обоих.
final class Followed: Sendable {
    let scheduler = Mutex<CheckScheduler?>(nil)
}
