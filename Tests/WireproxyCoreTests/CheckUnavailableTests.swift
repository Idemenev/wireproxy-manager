import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Прокси в состоянии `Check unavailable` (FR-073, R-12): в проверку не
/// входит и из этого состояния выходит только вместе с экземпляром процесса.
@Suite struct CheckUnavailableTests {
    typealias Harness = SchedulerHarness

    /// Восстановленный процесс: у SOCKS5-прокси учётные данные получить не удалось.
    static func adoptWithOneUnrecovered(_ h: Harness) async {
        await h.scheduler.processAdopted([Harness.http, Harness.unrecovered])
        #expect(await h.pending(1))
        #expect(await h.states == [.checking, .checkUnavailable])
    }

    @Test func unrecoveredProxyIsLeftOutOfEveryCheck() async throws {
        let h = Harness()
        await Self.adoptWithOneUnrecovered(h)
        h.complete(Harness.httpPort, .success)
        #expect(await h.reaches([.available(at: h.wall(0)), .checkUnavailable]))

        // Периодическая проверка (US2-36).
        h.advance(.seconds(60))
        #expect(await h.pending(1))
        h.complete(Harness.httpPort, Harness.refused)
        #expect(await h.reaches([.unavailable(reason: .connectionFailed, at: h.wall(60)), .checkUnavailable]))

        // Check Now: доступна, проверяет только проверяемый прокси (US2-38).
        #expect(await h.scheduler.checkNow() == .accepted)
        #expect(await h.pending(1))
        h.complete(Harness.httpPort, .success)
        #expect(await h.reaches([.available(at: h.wall(60)), .checkUnavailable]))

        // Выход из сна: второй — `Checking…`, первый остаётся (US2-34).
        await h.scheduler.systemDidWake()
        #expect(await h.states == [.checking, .checkUnavailable])
        h.advance(.seconds(5))
        #expect(await h.pending(1))
        h.complete(Harness.httpPort, .success)
        #expect(await h.reaches([.available(at: h.wall(65)), .checkUnavailable]))

        // Смена адреса проверки (US2-35).
        await h.scheduler.checkURLChanged(try #require(URL(string: "https://check.example.com/")))
        #expect(await h.states == [.checking, .checkUnavailable])
        #expect(await h.pending(1))
        h.complete(Harness.httpPort, .success)
        #expect(await h.reaches([.available(at: h.wall(65)), .checkUnavailable]))

        // Проба к нему не вызывалась ни разу; записи о его неудачной проверке нет;
        // пояснение о невосстановленных учётных данных записано один раз (история 3).
        #expect(h.probe.requests.allSatisfy { $0.proxyPort == Harness.httpPort })
        #expect(h.probe.requests.count == 5)
        #expect(h.logTexts == [
            "SOCKS5 proxy 127.0.0.1:11080: Proxy credentials could not be recovered. Restart wireproxy to resume connection checks.",
            "HTTP proxy 127.0.0.1:18088: Connection failed. Check target: www.gstatic.com:443. Error: POSIX 61.",
        ])
    }

    @Test func deadlineDoesNotApplyToTheUnrecoveredProxy() async {
        let h = Harness()
        await Self.adoptWithOneUnrecovered(h)

        h.advance(.seconds(5))

        // Срок истёк только для проверяемого прокси: одна запись о неудаче и пояснение.
        #expect(await h.reaches([.unavailable(reason: .timedOut, at: h.wall(5)), .checkUnavailable]))
        #expect(h.logTexts.count == 2)
    }

    @Test func whenNoProxyCanBeCheckedNothingRunsAtAll() async throws {
        let h = Harness()
        let unrecoveredHTTP = ProxyEndpoint(
            kind: .http, host: "127.0.0.1", port: Harness.httpPort, credentials: .notRecovered,
            credentialVariables: ProxyCredentialVariables(username: "WPM_HTTP_USERNAME", password: "WPM_HTTP_PASSWORD"))
        await h.scheduler.processAdopted([unrecoveredHTTP, Harness.unrecovered])
        let unavailable: [ConnectivityState] = [.checkUnavailable, .checkUnavailable]
        #expect(await h.states == unavailable)
        let before = await h.scheduler.schedule.generation

        // Десять минут, выход из сна, смена адреса проверки (US2-37).
        h.advance(.seconds(600))
        await h.scheduler.systemDidWake()
        h.advance(.seconds(10))
        await h.scheduler.checkURLChanged(try #require(URL(string: "https://check.example.com/")))
        h.advance(.seconds(120))

        #expect(await h.settles(pending: 0))
        #expect(h.probe.requests.isEmpty)
        #expect(h.clock.pendingTimerCount == 0)
        #expect(await h.states == unavailable)
        // Check Now недоступна.
        #expect(await h.scheduler.checkNow() == .rejected)
        #expect(h.probe.requests.isEmpty)
        // Метка поколения при выходе из сна и смене адреса заменяется, и только.
        #expect(await h.scheduler.schedule.generation != before)
        // Записей о неудачной проверке нет; пояснения — по одному на прокси (история 3).
        #expect(h.logTexts.count == 2)
        #expect(h.logTexts.allSatisfy { $0.hasSuffix("Proxy credentials could not be recovered. Restart wireproxy to resume connection checks.") })
    }

    @Test func restartResumesTheChecksOfTheProxy() async {
        let h = Harness()
        await Self.adoptWithOneUnrecovered(h)

        // Перезапуск по команде пользователя: новый экземпляр запущен приложением.
        await h.scheduler.processStopped()
        #expect(await h.states.isEmpty)
        #expect(await h.startProcess())

        #expect(await h.states == [.checking, .checking])
        h.completeBoth(.success)
        #expect(await h.reaches([.available(at: h.wall(0)), .available(at: h.wall(0))]))
        #expect(h.probe.requests.last?.credentials == Harness.credentials)
    }
}
