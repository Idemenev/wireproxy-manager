import Foundation
import ProbeStubs
import Synchronization
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Матрица пробы соединения (R-12; FR-048 — FR-051, SC-014): заглушка прокси
/// и заглушка целевого сервера на loopback записывают каждое соединение.
/// Имя цели — `localhost`: оно разрешается локально, поэтому обход прокси был
/// бы виден как соединение не от заглушки прокси. Все серверы тестов слушают
/// только на loopback.
@Suite struct ProbeMatrixTests {
    static let credentials = ProxyCredentials(username: "wpm-test-user", password: "wpm-test-password")

    enum Target: Sendable, CaseIterable {
        case name, ipv4, ipv6

        var host: String {
            switch self {
            case .name: "localhost"
            case .ipv4: "127.0.0.1"
            case .ipv6: "[::1]"
            }
        }
    }

    enum Proxy: Sendable {
        case open
        /// Требует имя и пароль `credentials`.
        case requiresCredentials
        case silent
        case closed
    }

    /// Одна проверка: что вернула проба и что записали заглушки.
    struct Observation {
        var outcome: ProbeOutcome
        /// Адрес единственного соединения пробы.
        var remoteEndpoint: String?
        /// От вызова пробы до момента, когда она выдала итог ожидающему: после
        /// закрытия соединения, непосредственно перед возобновлением его задачи.
        /// Измеряется по часам пробы, а не по возобновлению теста: исполнитель
        /// тестов, занятый параллельными тестами, возобновляет ожидающего с задержкой.
        var elapsed: Duration
        var proxyPort: UInt16
        var proxyConnections: [FakeWireproxyInstallation.ProxyConnection]
        /// Сколько соединений принял прокси, не считая того, которым тест ждал его готовности.
        var proxyConnectionCount: Int
        var targetConnectionPorts: [UInt16]
        var targetRequests: [TargetServer.Request]
        /// Через сколько после возврата пробы молчащий прокси увидел закрытие её соединения; пусто — не увидел за 2 секунды.
        var closedAfter: Duration?

        /// Прямых соединений нет: каждое соединение, принятое целью, пришло с
        /// исходящего порта заглушки прокси.
        var noDirectConnection: Bool {
            let outgoing = Set(proxyConnections.compactMap(\.outgoingPort))
            return targetConnectionPorts.allSatisfy(outgoing.contains)
        }

        var targetWasReachedOnlyThroughTheProxy: Bool { !targetConnectionPorts.isEmpty && noDirectConnection }

        /// Единственное соединение пробы установлено с адресом прокси.
        var onlyConnectionWentToTheProxy: Bool { remoteEndpoint == "127.0.0.1:\(proxyPort)" }
    }

    /// Срок одной проверки (FR-026).
    static let timeLimit: TimeInterval = 5

    /// Срок проверки через `seconds` от этого момента на шкале системных часов: так его задаёт планировщик.
    static func deadline(in seconds: TimeInterval) -> MonotonicInstant {
        SystemClock().now().advanced(by: .milliseconds(Int64(seconds * 1000)))
    }

    static func freePort() throws -> UInt16 {
        try #require(LoopbackPort.free())
    }

    /// Ждёт, пока порт не начнёт принимать соединения.
    static func waitForListener(port: UInt16) {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let candidate = socket(AF_INET, SOCK_STREAM, 0)
            let connected = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(candidate, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
            }
            close(candidate)
            if connected { return }
            usleep(5000)
        }
    }

    /// Выполняет одну проверку через заглушку прокси к заглушке цели.
    static func observe(
        _ kind: ProxyKind, proxy: Proxy = .open, presenting: ProxyCredentials? = nil, target: Target = .name,
        server: TargetServer, expecting: ExpectedResponse = .noContent, host: String? = nil, forwardTo: String? = nil,
        trust: TunnelProbe.TrustPolicy? = nil, timeLimit: TimeInterval = ProbeMatrixTests.timeLimit,
        proxyFields: [String] = [], checkURL: URL? = nil, settlingJournal: Bool = false, cancelledBeforeTheCheck: Bool = false,
        cancelledOnceConnected: Bool = false
    ) async throws -> Observation {
        let port = try freePort()
        let fake = try FakeWireproxyInstallation()
        var fields = [#""kind": "\#(kind.rawValue)""#, #""address": "127.0.0.1:\#(port)""#] + proxyFields
        // Имя, которое не разрешается нигде, «разрешает» сама заглушка прокси.
        if let forwardTo { fields.append(#""forwardTo": "\#(forwardTo)""#) }
        switch proxy {
        case .open: break
        case .requiresCredentials:
            fields += [#""username": "\#(credentials.username)""#, #""password": "\#(credentials.password)""#]
        case .silent: fields.append(#""silent": true"#)
        case .closed: fields.append(#""closed": true"#)
        }
        // Срок жизни с запасом: если сигнал по токену не отправлен, заглушка завершится сама.
        try fake.writeControl(#"{"run": {"proxies": [{\#(fields.joined(separator: ", "))}], "exitAfterMilliseconds": 60000}}"#)
        let process = try fake.launch()
        let launched = try TestProcessSignals.system.token(process.processIdentifier)
        defer { TestProcessSignals.system.terminate(launched) }
        _ = try fake.waitForJournal(count: 1)
        // До записи первого соединения заглушка прокси сама соединений не принимала.
        let known = proxy == .closed ? 0 : 1
        if proxy != .closed { waitForListener(port: port) }
        // Соединение, которым тест ждал готовности, записано до проверки: дальше в журнале — только её соединения.
        _ = try fake.waitForConnections(count: known)

        let probe = TunnelProbe(trust: try trust ?? .anchors([TestCertificate.trusted.get().rootDER]))
        var request = ProbeRequest(
            proxyKind: kind, proxyHost: "127.0.0.1", proxyPort: port, credentials: presenting,
            checkURL: try checkURL ?? #require(URL(string: "https://\(host ?? target.host):\(server.port)/generate_204?probe=1")),
            expectedResponse: expecting, deadline: Self.deadline(in: timeLimit))
        let started = SystemClock().now()
        request.deadline = started.advanced(by: .milliseconds(Int64(timeLimit * 1000)))
        let result: (outcome: ProbeOutcome, remoteEndpoint: String?, decidedAt: MonotonicInstant?, deliveredAt: MonotonicInstant)
        if cancelledBeforeTheCheck {
            // Задача отменена раньше, чем проба вызвана.
            result = await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return await probe.checkCollectingEvidence(request)
            }.value
        } else if cancelledOnceConnected {
            let checking = Task { await probe.checkCollectingEvidence(request) }
            // Отмена — когда прокси принял соединение проверки: это подтверждено его
            // журналом, а не паузой. Ожидание не занимает поток исполнителя.
            var accepted = try fake.connections().count
            let limit = ContinuousClock.now + .seconds(5)
            while accepted <= known, ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(5))
                accepted = try fake.connections().count
            }
            guard accepted == known + 1 else {
                checking.cancel()
                _ = await checking.value
                throw NoProbeConnection(accepted: accepted - known)
            }
            checking.cancel()
            result = await checking.value
        } else {
            result = await probe.checkCollectingEvidence(request)
        }
        let returned = ContinuousClock.now
        let elapsed = started.duration(to: result.deliveredAt)
        // Фактическое закрытие соединения видит молчащий прокси: клиент закрыл
        // сокет — конец потока либо сброс. Наблюдается именно соединение пробы:
        // соединение, которым тест ждал готовности заглушки, записано в журнале
        // раньше и отброшено; у пробы соединение должно быть ровно одно.
        var closedAfter: Duration?
        let own = proxy == .silent ? Array(try fake.connections().dropFirst(known)) : []
        if own.count == 1, own[0].outcome == "silent" {
            let port = own[0].clientPort
            while ContinuousClock.now - returned < .seconds(2), closedAfter == nil {
                if fake.closedClientPorts().contains(port) {
                    closedAfter = ContinuousClock.now - returned
                } else if Task.isCancelled {
                    // Тест отмены: задача отменена, ожидание без приостановки.
                    usleep(2000)
                } else {
                    try? await Task.sleep(for: .milliseconds(2))
                }
            }
        }
        // Соединение, которым тест ждал готовности заглушки, из журнала исключается.
        // Проверка, что соединений не было: запись о соединении, если оно было, успевает появиться.
        if settlingJournal { try await Task.sleep(for: .milliseconds(300)) }
        let recorded = try fake.connections()
        let connections = Array(recorded.dropFirst(proxy == .silent ? known : 0)).filter { $0.target != nil || $0.outcome == "silent" || $0.username != nil || proxy != .open }
        return Observation(
            outcome: result.outcome, remoteEndpoint: result.remoteEndpoint, elapsed: elapsed, proxyPort: port,
            proxyConnections: connections, proxyConnectionCount: recorded.count - known,
            targetConnectionPorts: server.connectionPorts, targetRequests: server.requests, closedAfter: closedAfter)
    }

    /// Прокси не записал ровно одно соединение проверки к моменту отмены.
    struct NoProbeConnection: Error {
        var accepted: Int
    }

    static func trustedServer(_ response: TargetServer.Response = .status(204)) throws -> TargetServer {
        try TargetServer(certificate: try TestCertificate.trusted.get(), response: response)
    }

    // MARK: - Успешный ответ

    static let successCases: [(ProxyKind, Bool, Target)] = [ProxyKind.http, .socks5].flatMap { kind in
        [false, true].flatMap { withCredentials in Target.allCases.map { (kind, withCredentials, $0) } }
    }

    @Test(arguments: successCases)
    func successfulCheckReachesTheTargetOnlyThroughTheProxy(kind: ProxyKind, withCredentials: Bool, target: Target) async throws {
        let server = try Self.trustedServer()
        let seen = try await Self.observe(
            kind, proxy: withCredentials ? .requiresCredentials : .open, presenting: withCredentials ? Self.credentials : nil,
            target: target, server: server)

        #expect(seen.outcome == .success)
        #expect(seen.targetWasReachedOnlyThroughTheProxy)
        #expect(seen.onlyConnectionWentToTheProxy, "\(seen.remoteEndpoint ?? "none"), proxy port \(seen.proxyPort)")
        #expect(seen.targetRequests.count == 1)
        let tunnel = try #require(seen.proxyConnections.last { $0.outcome == "connected" })
        if target == .name {
            // Имя разрешает прокси: он получил имя узла, а не адрес (FR-049).
            #expect(tunnel.target == "localhost" && tunnel.targetKind == "name")
        }
        #expect(tunnel.targetPort == server.port)
        if withCredentials {
            #expect(tunnel.username == Self.credentials.username && tunnel.password == Self.credentials.password)
        }
    }

    @Test(arguments: [ProxyKind.http, .socks5])
    func anySuccessCodeIsAcceptedOnlyForTheAddressOfTheUser(kind: ProxyKind) async throws {
        // Адрес пользователя: любой код 2xx (FR-022).
        let custom = try Self.trustedServer(.status(200))
        let accepted = try await Self.observe(kind, server: custom, expecting: .anySuccess)
        #expect(accepted.outcome == .success)
        #expect(accepted.targetWasReachedOnlyThroughTheProxy)

        // Адрес по умолчанию: только 204; другой код 2xx — неожиданный ответ.
        let standard = try Self.trustedServer(.status(200))
        let refused = try await Self.observe(kind, server: standard, expecting: .noContent)
        #expect(refused.outcome == .failure(reason: .unexpectedResponse, systemErrorCode: nil))

        let failing = try Self.trustedServer(.status(503))
        let failed = try await Self.observe(kind, server: failing, expecting: .anySuccess)
        #expect(failed.outcome == .failure(reason: .unexpectedResponse, systemErrorCode: nil))
    }

    // MARK: - Отказы

    static func isFailure(_ outcome: ProbeOutcome, _ reason: CheckFailureReason) -> Bool {
        if case .failure(reason, _) = outcome { true } else { false }
    }

    @Test(arguments: [ProxyKind.http, .socks5])
    func wrongCredentialsFailWithoutAConnectionToTheTarget(kind: ProxyKind) async throws {
        let server = try Self.trustedServer()
        let wrong = ProxyCredentials(username: Self.credentials.username, password: "wpm-test-wrong")
        let seen = try await Self.observe(kind, proxy: .requiresCredentials, presenting: wrong, server: server)

        #expect(Self.isFailure(seen.outcome, .connectionFailed))
        #expect(seen.targetConnectionPorts.isEmpty)
        #expect(seen.proxyConnections.allSatisfy { $0.outgoingPort == nil })
        // Прокси получил именно предъявленный пароль.
        #expect(seen.proxyConnections.contains { $0.password == "wpm-test-wrong" })
        #expect(seen.onlyConnectionWentToTheProxy)

        // Без учётных данных — тот же итог.
        let anonymous = try await Self.observe(kind, proxy: .requiresCredentials, server: server)
        #expect(Self.isFailure(anonymous.outcome, .connectionFailed))
        #expect(server.connectionPorts.isEmpty)
        // Отказ приходит заведомо раньше срока проверки: она не ждёт ни повтора,
        // ни ввода пароля в системном окне — запросов пользователю нет.
        #expect(seen.elapsed < .seconds(3) && anonymous.elapsed < .seconds(3), "\(seen.elapsed), \(anonymous.elapsed)")
    }

    @Test(arguments: [ProxyKind.http, .socks5])
    func redirectIsAnUnexpectedResponseAndIsNotFollowed(kind: ProxyKind) async throws {
        let destination = try Self.trustedServer()
        let server = try Self.trustedServer(.redirect(to: "https://localhost:\(destination.port)/elsewhere"))
        let seen = try await Self.observe(kind, server: server)

        #expect(seen.outcome == .failure(reason: .unexpectedResponse, systemErrorCode: nil))
        // Исходная цель приняла запрос от заглушки прокси и вернула перенаправление.
        #expect(seen.targetWasReachedOnlyThroughTheProxy)
        #expect(seen.onlyConnectionWentToTheProxy)
        #expect(seen.targetRequests.count == 1)
        // Цель перенаправления не получила ни одного соединения (FR-050).
        #expect(destination.connectionPorts.isEmpty)
        #expect(seen.proxyConnections.allSatisfy { $0.targetPort != destination.port })
    }

    @Test(arguments: [ProxyKind.http, .socks5])
    func untrustedCertificateIsATLSError(kind: ProxyKind) async throws {
        let server = try TargetServer(certificate: try TestCertificate.untrusted.get())
        let seen = try await Self.observe(kind, server: server)

        #expect(Self.isFailure(seen.outcome, .tlsError))
        #expect(seen.targetWasReachedOnlyThroughTheProxy)
        // Запрос по недоверенному соединению не отправлен.
        #expect(seen.targetRequests.isEmpty)
    }

    @Test(arguments: [ProxyKind.http, .socks5], [Target.name, .ipv4])
    func closedProxyPortFailsWithoutADirectConnection(kind: ProxyKind, target: Target) async throws {
        let server = try Self.trustedServer()
        let seen = try await Self.observe(kind, proxy: .closed, target: target, server: server)

        #expect(Self.isFailure(seen.outcome, .connectionFailed))
        // Напрямую, минуя прокси, приложение к цели не обращается (FR-048).
        #expect(seen.targetConnectionPorts.isEmpty)
        // Отказ — сразу, а не по сроку проверки.
        #expect(seen.elapsed < .seconds(3))
    }

    @Test(arguments: [ProxyKind.http, .socks5])
    func silentProxyTimesOutExactlyAtTheLimit(kind: ProxyKind) async throws {
        let server = try Self.trustedServer()
        let seen = try await Self.observe(kind, proxy: .silent, server: server)

        #expect(Self.isFailure(seen.outcome, .timedOut))
        #expect(seen.elapsed >= .seconds(5) && seen.elapsed < .milliseconds(5700), "elapsed \(seen.elapsed)")
        #expect(seen.targetConnectionPorts.isEmpty)
    }

    @Test func cancelledCheckEndsAtOnce() async throws {
        // Отмена задачи отменяет запрос: проверка не ждёт своего срока.
        let server = try Self.trustedServer()
        let seen = try await Self.observe(.http, proxy: .silent, server: server, cancelledOnceConnected: true)
        // Время — от вызова пробы до её итога, по часам пробы: срок в 5 секунд она не ждала.
        #expect(seen.elapsed < .seconds(3), "elapsed \(seen.elapsed)")
        #expect(Self.isFailure(seen.outcome, .connectionFailed))
        #expect(server.connectionPorts.isEmpty)
        // Соединение проверки — одно, и оно фактически закрыто: прокси увидел конец потока.
        #expect(seen.proxyConnectionCount == 1)
        #expect(seen.closedAfter != nil, "the proxy did not see the connection of the probe closed")
    }

    @Test(arguments: [ProxyKind.http, .socks5])
    func checkURLWithAnOverflowingPortOpensNoConnection(kind: ProxyKind) async throws {
        // Финальное ревью US2 (FR-044): порт адреса проверки не помещается в
        // число, `URL.port` — `nil`; проба не подставляет вместо него 443.
        let server = try Self.trustedServer()
        let seen = try await Self.observe(
            kind, server: server, checkURL: URL(string: "https://localhost:18446744073709551616/generate_204"),
            settlingJournal: true)

        #expect(Self.isFailure(seen.outcome, .connectionFailed))
        #expect(seen.proxyConnectionCount == 0)
        #expect(seen.targetConnectionPorts.isEmpty)
    }

    @Test(arguments: [ProxyKind.http, .socks5])
    func checkCancelledBeforeItBeginsOpensNoConnection(kind: ProxyKind) async throws {
        // Задача отменена раньше вызова пробы: соединение с прокси не начинается вовсе.
        let server = try Self.trustedServer()
        let seen = try await Self.observe(kind, server: server, settlingJournal: true, cancelledBeforeTheCheck: true)

        #expect(Self.isFailure(seen.outcome, .connectionFailed))
        #expect(seen.proxyConnectionCount == 0)
        #expect(seen.targetConnectionPorts.isEmpty)
    }

    @Test(arguments: [ProxyKind.http, .socks5])
    func checkWhoseDeadlineHasAlreadyPassedOpensNoConnection(kind: ProxyKind) async throws {
        // Проба получила исполнение после срока: соединение с прокси не начинается.
        let server = try Self.trustedServer()
        let seen = try await Self.observe(kind, server: server, timeLimit: -1, settlingJournal: true)

        #expect(Self.isFailure(seen.outcome, .timedOut))
        #expect(seen.proxyConnectionCount == 0)
        #expect(seen.targetConnectionPorts.isEmpty)
    }

    @Test(arguments: [ProxyKind.http, .socks5])
    func connectionIsActuallyClosedWhenTheCheckTimesOut(kind: ProxyKind) async throws {
        // Не запрос отмены, а закрытие: молчащий прокси видит конец потока вскоре после возврата пробы.
        let server = try Self.trustedServer()
        let seen = try await Self.observe(kind, proxy: .silent, server: server, timeLimit: 1)

        #expect(Self.isFailure(seen.outcome, .timedOut))
        // Соединение пробы — одно, и закрыто именно оно.
        #expect(seen.proxyConnectionCount == 1)
        let closedAfter = try #require(seen.closedAfter, "the proxy did not see the connection of the probe closed")
        #expect(closedAfter < .milliseconds(500), "closed after \(closedAfter)")
    }

    @Test func measuredTimeOfACheckIncludesEverythingTheProbeDoesBeforeItHandsOverTheOutcome() async throws {
        // Обработчик окончания проверки задержан — барьером, а не паузой. Время
        // проверки измеряется до выдачи итога, поэтому задержка в него входит;
        // момент выбора итога её не содержит.
        let port = try Self.freePort()
        let entered = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let releasedAt = Mutex<MonotonicInstant?>(nil)
        Thread {
            entered.wait()
            releasedAt.withLock { $0 = SystemClock().now() }
            proceed.signal()
        }.start()
        let probe = TunnelProbe(trust: .anchors([try TestCertificate.trusted.get().rootDER]))
        // Порт никто не слушает: проверка оканчивается отказом сразу.
        let checked = await probe.checkCollectingEvidence(
            ProbeRequest(
                proxyKind: .http, proxyHost: "127.0.0.1", proxyPort: port, credentials: nil,
                checkURL: try #require(URL(string: "https://localhost/generate_204")), deadline: Self.deadline(in: 5)),
            whileFinishing: {
                entered.signal()
                proceed.wait()
            })

        let released = try #require(releasedAt.withLock { $0 })
        #expect(Self.isFailure(checked.outcome, .connectionFailed))
        let decided = try #require(checked.decidedAt)
        #expect(decided <= released)
        #expect(checked.deliveredAt >= released)
    }

    // MARK: - Сертификат и имя узла (FR-051)

    @Test(arguments: [ProxyKind.http, .socks5])
    func certificateThatDoesNotNameTheHostIsATLSError(kind: ProxyKind) async throws {
        // Сертификат доверенного корня выдан другим именам: сверка имени узла не проходит.
        let server = try Self.trustedServer()
        let seen = try await Self.observe(kind, server: server, host: TestCertificate.foreignName, forwardTo: "127.0.0.1")

        #expect(Self.isFailure(seen.outcome, .tlsError))
        #expect(seen.targetRequests.isEmpty)
        #expect(seen.noDirectConnection)
        // Имя, которого приложение разрешить не может, получил и «разрешил» прокси (FR-049).
        #expect(seen.proxyConnections.contains { $0.target == TestCertificate.foreignName && $0.targetKind == "name" && $0.outcome == "connected" })
    }

    @Test(arguments: [ProxyKind.http, .socks5])
    func systemTrustRejectsACertificateOfAnUnknownRoot(kind: ProxyKind) async throws {
        // Политика приложения — системная: тестовому корню система не доверяет.
        let server = try Self.trustedServer()
        let seen = try await Self.observe(kind, server: server, trust: .system)

        #expect(Self.isFailure(seen.outcome, .tlsError))
        #expect(seen.targetRequests.isEmpty)
        #expect(seen.targetWasReachedOnlyThroughTheProxy)
    }

    // MARK: - Цель недостижима через прокси

    @Test(arguments: [ProxyKind.http, .socks5])
    func targetThatTheProxyCannotReachIsAConnectionFailure(kind: ProxyKind) async throws {
        // Прокси не может соединиться с целью либо разрешить её имя (US2-15).
        let server = try Self.trustedServer()
        let seen = try await Self.observe(kind, server: server, host: "localhost", forwardTo: "unreachable.wpm-test.invalid")

        #expect(Self.isFailure(seen.outcome, .connectionFailed))
        #expect(seen.targetConnectionPorts.isEmpty)
        #expect(seen.proxyConnections.contains { $0.outcome == "unreachable" })
    }

    // MARK: - Срок и ошибки запроса

    @Test func timeLimitCoversTheWholeCheckAndNotOnlyTheProxy() async throws {
        // Прокси отвечает, туннель установлен, а цель за ним молчит: срок общий.
        let silent = try FakeWireproxyInstallation()
        let targetPort = try Self.freePort()
        try silent.writeControl(
            #"{"run": {"proxies": [{"kind": "http", "address": "127.0.0.1:\#(targetPort)", "silent": true}], "exitAfterMilliseconds": 60000}}"#)
        let target = try silent.launch()
        let targetToken = try TestProcessSignals.system.token(target.processIdentifier)
        defer { TestProcessSignals.system.terminate(targetToken) }
        Self.waitForListener(port: targetPort)
        let fake = try FakeWireproxyInstallation()
        let proxyPort = try Self.freePort()
        try fake.writeControl(
            #"{"run": {"proxies": [{"kind": "socks5", "address": "127.0.0.1:\#(proxyPort)"}], "exitAfterMilliseconds": 60000}}"#)
        let proxy = try fake.launch()
        let proxyToken = try TestProcessSignals.system.token(proxy.processIdentifier)
        defer { TestProcessSignals.system.terminate(proxyToken) }
        Self.waitForListener(port: proxyPort)

        let probe = TunnelProbe(trust: .anchors([try TestCertificate.trusted.get().rootDER]))
        let started = SystemClock().now()
        let checked = await probe.checkCollectingEvidence(
            ProbeRequest(
                proxyKind: .socks5, proxyHost: "127.0.0.1", proxyPort: proxyPort, credentials: nil,
                checkURL: try #require(URL(string: "https://localhost:\(targetPort)/generate_204")),
                deadline: started.advanced(by: .seconds(1))))
        let outcome = checked.outcome
        let elapsed = started.duration(to: checked.deliveredAt)

        #expect(Self.isFailure(outcome, .timedOut))
        #expect(elapsed >= .seconds(1) && elapsed < .milliseconds(2500), "elapsed \(elapsed)")
        #expect(try fake.waitForConnections(count: 1).contains { $0.outcome == "connected" })
    }
}
