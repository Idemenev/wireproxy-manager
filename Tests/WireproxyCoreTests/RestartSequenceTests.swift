import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Перезапуск: подготовка до остановки, запуск после неё (FR-010, R-03, SC-016 — SC-018).
@Suite struct RestartSequenceTests {
    typealias Harness = SupervisorHarness

    static let invalid = Harness.wireguard + "[http]\nBindAddress = 0.0.0.0:18088\n"
    static let changed = Harness.wireguard + "[http]\nBindAddress = 127.0.0.1:18089\n"

    /// Стенд с работающим процессом; журнал начинается с команды Restart.
    static func running() async -> Harness {
        let h = Harness()
        h.exitOnInterrupt()
        _ = await h.supervisor.start()
        h.journal.clear()
        return h
    }

    @Test func successfulRestartChecksBeforeTheStopAndLaunchesLast() async {
        let h = await Self.running()

        #expect(await h.supervisor.restart() == .accepted)

        // Проверка `-n` — раньше `SIGINT`; адреса и сверка файлов — после завершения; запуск — последним.
        #expect(
            h.journal.all == [
                "read files", "preflight", "signal interrupt", "terminated", "check addresses", "read files", "launch",
            ])
        let status = await h.status
        #expect(status.process == .running)
        #expect(status.notice == nil)
        #expect(status.managed?.token == Harness.token(h.pid(2)))
        #expect(h.launcher.launches.count == 2)
        #expect(h.launcher.runningPIDs == [h.pid(2)])
        #expect(Array(h.publishedLabels.suffix(4)) == ["Running", "Stopping", "Starting", "Running"])
    }

    @Test func refusalOfTheConfigurationLeavesThePreviousInstanceRunning() async {
        let h = await Self.running()
        h.reader.setFile(Self.invalid, at: Harness.configPath)

        #expect(await h.supervisor.restart() == .accepted)

        // Перезапуск отклонён с причиной: сигналов нет, прежний экземпляр работает (US1-47).
        let status = await h.status
        #expect(status.process == .running)
        #expect(status.isPreparingRestart == false)
        guard case .configurationRefused(let message) = status.notice else {
            Issue.record("no refusal notice")
            return
        }
        #expect(MessageCatalogue.text(for: message).hasPrefix("Configuration refused: BindAddress is not a loopback address."))
        #expect(h.sender.sent.isEmpty)
        #expect(h.journal.all == ["read files"])
        #expect(h.launcher.runningPIDs == [h.pid(1)])
        #expect(status.managed?.token == Harness.token(h.pid(1)))
    }

    @Test(arguments: [PreflightResult.rejected(.exitCode(1)), .timedOut, .notStarted(nil)])
    func refusalOfThePreflightLeavesThePreviousInstanceRunning(result: PreflightResult) async {
        // В том числе процесс проверки, который завис и был завершён через 10 секунд.
        let h = await Self.running()
        h.preflight.setResults([result])

        #expect(await h.supervisor.restart() == .accepted)

        let status = await h.status
        #expect(status.process == .running)
        #expect(status.notice == result.refusalMessage(configPath: Harness.configPath, executablePath: Harness.binary).map(OperationNotice.configurationRefused))
        #expect(h.sender.sent.isEmpty)
        #expect(h.journal.all == ["read files", "preflight"])
        #expect(h.launcher.runningPIDs == [h.pid(1)])
        // Отказ при подготовке Restart записан сообщением приложения (ревью US3, замечание 3).
        let message = result.refusalMessage(configPath: Harness.configPath, executablePath: Harness.binary)
        #expect(h.logTexts.last == message.map(MessageCatalogue.text(for:)))
    }

    @Test func commandsAreUnavailableWhileTheRestartIsBeingPrepared() async {
        let h = await Self.running()
        h.preflight.hold()
        let restarting = Task { await h.supervisor.restart() }
        #expect(await h.eventually { await h.status.isPreparingRestart })

        // Надпись состояния остаётся `Running`, но команды не принимаются (FR-011).
        #expect(await h.status.process == .running)
        #expect(await h.supervisor.start() == .rejected)
        #expect(await h.supervisor.stop() == .rejected)
        #expect(await h.supervisor.restart() == .rejected)
        #expect(h.sender.sent.isEmpty)

        h.preflight.resume()
        #expect(await restarting.value == .accepted)
        #expect(await h.status.process == .running)
        #expect(await h.status.isPreparingRestart == false)
        #expect(h.launcher.launches.count == 2)
    }

    @Test func addressTakenAfterTheStopBlocksTheLaunch() async {
        let h = await Self.running()
        h.probe.setOccupied([
            ListenAddress(host: "127.0.0.1", port: 18088, transport: .tcp), ListenAddress(host: "127.0.0.1", port: 11080, transport: .tcp),
        ])

        #expect(await h.supervisor.restart() == .accepted)

        // Остановка успешна, показано `Stopped`; прежний экземпляр не восстановлен (FR-058).
        let status = await h.status
        #expect(status.process == .stopped)
        #expect(status.notice.map { MessageCatalogue.text(for: $0.message) } == "Proxy address unavailable: 127.0.0.1:18088, 127.0.0.1:11080")
        #expect(h.launcher.launches.count == 1)
        #expect(h.launcher.runningPIDs.isEmpty)
        #expect(h.store.content == .absent)
        // Процессу, занимающему адреса, сигналов нет: единственный сигнал получил прежний экземпляр.
        #expect(h.sender.sent.map(\.token) == [Harness.token(h.pid(1))])
        #expect(Array(h.journal.all.suffix(2)) == ["terminated", "check addresses"])
    }

    @Test func fileChangedAfterTheCheckIsCheckedAgainAndLaunched() async {
        let h = await Self.running()
        // Файл изменён между проверкой и запуском: при сверке приходит новое допустимое содержимое.
        h.reader.setResults(
            [
                .success(ConfigFileContent(path: Harness.configPath, device: 1, inode: 100, data: Data(Harness.config.utf8))),
                .success(ConfigFileContent(path: Harness.configPath, device: 1, inode: 100, data: Data(Self.changed.utf8))),
            ], at: Harness.configPath)

        #expect(await h.supervisor.restart() == .accepted)

        #expect(
            h.journal.all == [
                "read files", "preflight", "signal interrupt", "terminated", "check addresses", "read files", "read files",
                "preflight", "check addresses", "read files", "launch",
            ])
        let status = await h.status
        #expect(status.process == .running)
        #expect(status.managed?.listeners.map(\.port) == [18089])
        #expect(h.preflight.requests.last?.snapshot == h.launcher.launches.last?.request.standardInput)
    }

    @Test func invalidFileAfterTheStopBlocksTheLaunchAndThePreviousInstanceIsNotRestored() async {
        let h = await Self.running()
        h.reader.setResults(
            [
                .success(ConfigFileContent(path: Harness.configPath, device: 1, inode: 100, data: Data(Harness.config.utf8))),
                .success(ConfigFileContent(path: Harness.configPath, device: 1, inode: 100, data: Data(Self.invalid.utf8))),
            ], at: Harness.configPath)

        #expect(await h.supervisor.restart() == .accepted)

        let status = await h.status
        #expect(status.process == .stopped)
        guard case .configurationRefused = status.notice else {
            Issue.record("no refusal notice")
            return
        }
        #expect(h.launcher.launches.count == 1)
        #expect(h.launcher.runningPIDs.isEmpty)
        #expect(h.store.content == .absent)
    }

    @Test func previousInstanceThatDoesNotStopKeepsRunningAndNothingIsLaunched() async {
        // Прежний экземпляр не завершился за 6 секунд: новый не запускается (US1-19).
        let h = Harness()
        _ = await h.supervisor.start()
        h.journal.clear()
        let restarting = Task { await h.supervisor.restart() }
        #expect(await h.eventually { h.clock.pendingTimerCount == 2 })
        h.clock.advance(by: .seconds(5))
        #expect(await h.eventually { h.sender.sent.count == 2 })
        h.clock.advance(by: .seconds(1))

        #expect(await restarting.value == .accepted)
        let status = await h.status
        #expect(status.process == .running)
        #expect(status.notice == .stopFailed)
        #expect(h.launcher.launches.count == 1)
        #expect(h.journal.all == ["read files", "preflight", "signal interrupt", "signal kill"])
        #expect(status.managed?.token == Harness.token(h.pid(1)))
    }

    @Test func lateExitOfThePreviousInstanceDoesNotResumeTheRestart() async {
        // Остановка не удалась, перезапуск отменён; позже прежний экземпляр всё же завершился.
        let h = Harness()
        _ = await h.supervisor.start()
        h.journal.clear()
        let restarting = Task { await h.supervisor.restart() }
        #expect(await h.eventually { h.clock.pendingTimerCount == 2 })
        h.clock.advance(by: .seconds(5))
        #expect(await h.eventually { h.sender.sent.count == 2 })
        h.clock.advance(by: .seconds(1))
        #expect(await restarting.value == .accepted)
        #expect(await h.status.notice == .stopFailed)

        h.launcher.terminate(pid: h.pid(1), with: .signaled(signal: 9))

        // Завершение от сигнала приложения — `Stopped`; новый экземпляр сам не запускается.
        #expect(await h.reaches(.stopped))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await h.status == SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil))
        #expect(h.launcher.launches.count == 1)
        #expect(h.journal.all == ["read files", "preflight", "signal interrupt", "signal kill"])
        #expect(h.store.content == .absent)
    }

    @Test func launchErrorAfterTheStopIsAFailure() async {
        // Прежний экземпляр остановлен, новый не удалось запустить: `Failed (launch error)`, а не `Stopped`.
        let h = await Self.running()
        h.launcher.failNextLaunch(with: ProcessLaunchFailure(error: SystemErrorInfo(category: .posix, code: ENOEXEC)))

        #expect(await h.supervisor.restart() == .accepted)

        let status = await h.status
        #expect(status.process == .failed(.launchError))
        #expect(status.process.label == "Failed (launch error)")
        #expect(status.notice == nil)
        #expect(status.managed == nil)
        // Прежний экземпляр остановлен и не восстанавливается; записи экземпляра нет.
        #expect(h.sender.sent.map(\.signal) == [.interrupt])
        #expect(h.launcher.runningPIDs.isEmpty)
        #expect(h.launcher.launches.count == 1)
        #expect(h.store.content == .absent)
        #expect(h.journal.all == ["read files", "preflight", "signal interrupt", "terminated", "check addresses", "read files", "launch"])
        #expect(h.logTexts.contains { $0.hasPrefix("Launch failed.") })
    }

    @Test func newInstanceUsesThePathsOfTheSettingsAtTheTimeOfTheRestart() async {
        let h = await Self.running()
        let other = "/Users/tester/wireproxy/other.ini"
        h.reader.setFile(Self.changed, at: other, inode: 300)
        h.settings.set(other, for: .configPath)

        #expect(await h.supervisor.restart() == .accepted)

        #expect(await h.status.managed?.listeners.map(\.port) == [18089])
        #expect(h.reader.reads.suffix(2) == [other, other])
    }

    @Test func crashDuringThePreparationDoesNotStartANewInstance() async {
        // Прежний экземпляр завершился сам, пока шла подготовка: автоматического запуска нет (FR-014).
        let h = await Self.running()
        h.preflight.hold()
        let restarting = Task { await h.supervisor.restart() }
        #expect(await h.eventually { await h.status.isPreparingRestart })
        h.launcher.terminate(pid: h.pid(1), with: .exited(code: 4))
        #expect(await h.reaches(.failed(.exitCode(4))))
        h.preflight.resume()

        _ = await restarting.value
        #expect(await h.status.process == .failed(.exitCode(4)))
        #expect(await h.status.isPreparingRestart == false)
        #expect(h.launcher.launches.count == 1)
        #expect(h.sender.sent.isEmpty)
    }
}
