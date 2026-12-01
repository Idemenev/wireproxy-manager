import Foundation
import Synchronization
import WireproxyCore

/// Подставной запуск процессов: процессов не создаёт, запросы записывает,
/// а завершение «процесса» вызывает тест.
public final class FakeProcessLauncher: ProcessLauncher {
    public struct Launch: Sendable {
        public var pid: Int32
        public var request: ProcessLaunchRequest
    }

    private struct Running {
        var output: any OutputConsumer
        var onTermination: @Sendable (ProcessTermination) -> Void
    }

    private struct State {
        var nextPID: Int32 = 5000
        var nextFailure: ProcessLaunchFailure?
        var outputDiagnostic: DiagnosticMessage?
        var launches: [Launch] = []
        var running: [Int32: Running] = [:]
    }

    private let state = Mutex(State())

    public init() {}

    /// Следующий запуск завершится этой ошибкой.
    public func failNextLaunch(with failure: ProcessLaunchFailure) {
        state.withLock { $0.nextFailure = failure }
    }

    /// Запись о буфере вывода, которую вернёт каждый запуск.
    public func setOutputDiagnostic(_ diagnostic: DiagnosticMessage?) {
        state.withLock { $0.outputDiagnostic = diagnostic }
    }

    public var launches: [Launch] {
        state.withLock { $0.launches }
    }

    public var runningPIDs: [Int32] {
        state.withLock { $0.running.keys.sorted() }
    }

    public func launch(
        _ request: ProcessLaunchRequest,
        output: any OutputConsumer,
        onTermination: @escaping @Sendable (ProcessTermination) -> Void
    ) throws(ProcessLaunchFailure) -> LaunchedProcess {
        let diagnostic = state.withLock { $0.outputDiagnostic }
        let result = state.withLock { state -> Result<Int32, ProcessLaunchFailure> in
            if let failure = state.nextFailure {
                state.nextFailure = nil
                return .failure(failure)
            }
            state.nextPID += 1
            let pid = state.nextPID
            state.launches.append(Launch(pid: pid, request: request))
            state.running[pid] = Running(output: output, onTermination: onTermination)
            return .success(pid)
        }
        return LaunchedProcess(pid: try result.get(), outputDiagnostic: diagnostic)
    }

    /// Передаёт датаграмму вывода потребителю запущенного «процесса».
    public func emitOutput(_ bytes: [UInt8], pid: Int32) {
        let consumer = state.withLock { $0.running[pid]?.output }
        bytes.withUnsafeBytes { consumer?.consume(datagram: $0) }
    }

    /// Завершает «процесс»: потребитель получает конец вывода, обработчик — причину.
    public func terminate(pid: Int32, with termination: ProcessTermination) {
        let running = state.withLock { $0.running.removeValue(forKey: pid) }
        running?.output.outputEnded()
        running?.onTermination(termination)
    }
}
