import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Учётные данные прокси восстановленного процесса (R-08, FR-067, FR-073):
/// берутся из окружения самого процесса и только при итоге проверки
/// принадлежности «свой». Текущая конфигурация и окружение приложения для
/// работающего экземпляра не используются.
@Suite struct CredentialRecoveryTests {
    typealias Harness = SupervisorHarness

    static let marker = "6F1B2C3D-0000-4000-8000-0000000000CC"
    static let pid: Int32 = 4343
    static let start = ProcessStartTime(seconds: 1_796_040_002, microseconds: 0)
    static let httpVariables = ("WIREPROXY_MANAGER_HTTP_USERNAME_1", "WIREPROXY_MANAGER_HTTP_PASSWORD_1")
    static let socksVariables = ("WIREPROXY_MANAGER_SOCKS5_USERNAME_1", "WIREPROXY_MANAGER_SOCKS5_PASSWORD_1")
    static let httpCredentials = ProxyCredentials(username: "wpm-test-http-user", password: "wpm-test-http-password")
    static let socksCredentials = ProxyCredentials(username: "wpm-test-socks-user", password: "wpm-test-socks-password")
    /// Окружение, с которым процесс был запущен.
    static let launchEnvironment = [
        httpVariables.0: httpCredentials.username, httpVariables.1: httpCredentials.password,
        socksVariables.0: socksCredentials.username, socksVariables.1: socksCredentials.password,
    ]
    static let record = InstanceRecord.launching(
        bootSessionUUID: "TEST-BOOT-SESSION", launchMarker: marker, executablePath: Harness.binary,
        listeners: [.init(kind: .http, host: "127.0.0.1", port: 28088), .init(kind: .socks5, host: "127.0.0.1", port: 21080)],
        proxies: [
            .init(kind: .http, host: "127.0.0.1", port: 28088, usernameVariable: httpVariables.0, passwordVariable: httpVariables.1),
            .init(kind: .socks5, host: "127.0.0.1", port: 21080, usernameVariable: socksVariables.0, passwordVariable: socksVariables.1),
        ]
    ).running(pid: pid, pidVersion: Harness.token(pid).pidVersion, processStartTime: start)

    /// Прежний процесс работает с этим окружением; `marker` — что он отвечает на проверку принадлежности.
    static func processIsRunning(_ h: Harness, environment: [String: String] = launchEnvironment, marker: String? = marker) {
        var environment = environment
        environment["WIREPROXY_MANAGER_TOKEN"] = marker
        h.inspector.setTokens([.success(Harness.token(pid))], forPID: pid)
        h.inspector.setTraits(
            [.success(ProcessTraits(environment: environment, executablePath: Harness.binary, userID: Harness.user, startTime: start))],
            forPID: pid)
        h.inspector.setCandidates(.success([pid]))
        h.store.setContent(.record(record))
    }

    /// Проверяет прокси взятого под управление процесса и возвращает запросы пробы.
    static func checkRequests(_ proxies: [ProxyEndpoint]) async -> (requests: [ProbeRequest], states: [ConnectivityState]) {
        let s = SchedulerHarness()
        await s.scheduler.processAdopted(proxies)
        let checkable = proxies.filter { $0.credentials != .notRecovered }.count
        #expect(await s.pending(checkable))
        for proxy in proxies { s.complete(proxy.port, .success) }
        #expect(await s.eventually { await s.scheduler.run == nil })
        return (s.probe.requests, await s.states)
    }

    @Test func credentialsOfTheAdoptedProcessComeFromItsOwnEnvironment() async {
        // Сбой приложения, конфигурация не менялась: у HTTP и SOCKS5 разные учётные данные.
        let h = Harness()
        Self.processIsRunning(h)

        await h.supervisor.recover()

        let proxies = await h.status.managed?.proxies ?? []
        #expect(proxies.map(\.credentials) == [.present(Self.httpCredentials), .present(Self.socksCredentials)])
        // Каждому прокси предъявлены только свои.
        let checked = await Self.checkRequests(proxies)
        #expect(checked.requests.map(\.credentials) == [Self.httpCredentials, Self.socksCredentials])
        #expect(checked.requests.map(\.proxyPort) == [28088, 21080])
        #expect(checked.states.allSatisfy { if case .available = $0 { true } else { false } })
        // Значений в записи экземпляра нет: только имена служебных переменных.
        #expect(Self.record.proxies.map(\.usernameVariable) == [Self.httpVariables.0, Self.socksVariables.0])
    }

    @Test(arguments: ["password changed in the file", "file removed", "environment of the application changed"])
    func laterChangesOfTheConfigurationAreNotUsed(change: String) async {
        // После запуска процесса изменены файл конфигурации либо окружение приложения.
        let h = Harness()
        Self.processIsRunning(h)
        switch change {
        case "password changed in the file":
            h.reader.setFile(
                Harness.wireguard + "[http]\nBindAddress = 127.0.0.1:28088\nUsername = wpm-test-http-user\nPassword = wpm-test-new-password\n",
                at: Harness.configPath)
        case "file removed":
            h.settings.set("/Users/tester/wireproxy/removed.ini", for: .configPath)
        default:
            setenv(Self.httpVariables.1, "wpm-test-new-password", 1)
        }
        defer { unsetenv(Self.httpVariables.1) }

        await h.supervisor.recover()

        // Конфигурация при взятии под управление не читается вовсе.
        #expect(!h.journal.all.contains("read files"))
        let proxies = await h.status.managed?.proxies ?? []
        let checked = await Self.checkRequests(proxies)
        #expect(checked.requests.map(\.credentials) == [Self.httpCredentials, Self.socksCredentials])
        // Новый пароль прокси не предъявлялся ни разу.
        #expect(!checked.requests.contains { $0.credentials?.password == "wpm-test-new-password" })
        #expect(checked.states.allSatisfy { if case .available = $0 { true } else { false } })
    }

    @Test func valuesAreNotUsedUnlessTheProcessIsConfirmedAsOwn() async {
        // Процесс под записанным PID не отвечает как свой: маркер другой.
        let h = Harness()
        Self.processIsRunning(h, marker: "6F1B2C3D-0000-4000-8000-0000000000DD")

        await h.supervisor.recover()

        // Под управление не взят: его окружение не использовано, проверять нечего.
        #expect(await h.status.managed == nil)
        #expect(await h.status.process != .running)
    }

    @Test func proxyWhoseVariableIsMissingCannotBeCheckedAndTheOtherOneIs() async {
        // Запись называет переменную, которой у процесса нет.
        let h = Harness()
        var environment = Self.launchEnvironment
        environment[Self.socksVariables.1] = nil
        Self.processIsRunning(h, environment: environment)

        await h.supervisor.recover()

        // Процесс взят под управление: `Running`, сигналов и перезапуска нет.
        #expect(await h.status.process == .running)
        #expect(h.sender.sent.isEmpty)
        #expect(h.launcher.launches.isEmpty)
        let proxies = await h.status.managed?.proxies ?? []
        #expect(proxies.map(\.credentials) == [.present(Self.httpCredentials), .notRecovered])
        // Этому прокси запросов нет; его состояние — `Check unavailable`; второй проверяется.
        let checked = await Self.checkRequests(proxies)
        #expect(checked.requests.map(\.proxyPort) == [28088])
        #expect(checked.states.last == .checkUnavailable)
        #expect(checked.states.first != .checkUnavailable && checked.states.first != .checking)
    }

    @Test func proxyWithoutCredentialsNeedsNoRecovery() {
        // У секции нет ни имени, ни пароля: восстанавливать нечего.
        let open = InstanceRecord.Proxy(kind: .http, host: "127.0.0.1", port: 28088, usernameVariable: nil, passwordVariable: nil)
        #expect(CheckParameters.recoveredCredentials(of: open, from: [:]) == .none)
        // У секции только пароль: имя пустое, как при запуске.
        let passwordOnly = InstanceRecord.Proxy(
            kind: .http, host: "127.0.0.1", port: 28088, usernameVariable: nil, passwordVariable: Self.httpVariables.1)
        #expect(
            CheckParameters.recoveredCredentials(of: passwordOnly, from: Self.launchEnvironment)
                == .present(ProxyCredentials(username: "", password: Self.httpCredentials.password)))
        #expect(CheckParameters.recoveredCredentials(of: passwordOnly, from: [:]) == .notRecovered)
    }
}
