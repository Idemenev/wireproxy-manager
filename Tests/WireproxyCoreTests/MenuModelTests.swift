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

    static func commands(_ process: ProcessState, hasPaths: Bool = true, proxies: [ConnectivityState] = []) -> MenuModel.Commands {
        MenuModel(status: status(process), hasPaths: hasPaths, proxies: proxies).commands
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
            proxies: [.available(at: Date(timeIntervalSince1970: 0))])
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
        #expect(MenuModel(status: Self.status(.running), hasPaths: true, proxies: [.available(at: time)]).icon == .available)
        #expect(MenuModel(status: Self.status(.running), hasPaths: true, proxies: [.checking]).icon == .checking)
    }

    @Test func everyIconHasItsSymbolAndVoiceOverDescription() {
        let expected: [IconState: (String, String)] = [
            .stopped: ("circle", "Wireproxy stopped"),
            .checking: ("circle.dotted", "Wireproxy running, checking connection"),
            .available: ("checkmark.circle.fill", "Wireproxy running, connection available"),
            .unavailable: ("exclamationmark.triangle.fill", "Wireproxy running, connection unavailable"),
            .checkUnavailable: ("questionmark.circle", "Wireproxy running, connection check unavailable"),
            .failed: ("xmark.octagon.fill", "Wireproxy failed"),
        ]
        for icon in IconState.allCases {
            #expect(icon.symbolName == expected[icon]?.0)
            #expect(icon.accessibilityDescription == expected[icon]?.1)
        }
        // Шесть различимых состояний.
        #expect(Set(IconState.allCases.map(\.symbolName)).count == 6)
    }
}
