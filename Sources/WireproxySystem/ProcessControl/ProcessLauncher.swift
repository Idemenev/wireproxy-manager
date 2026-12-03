import Foundation
import WireproxyCore

/// Запуск управляемого процесса через `Foundation.Process` (R-06, R-07).
///
/// Процесс получает ровно аргументы и окружение запроса; из окружения
/// приложения не наследуется ничего. Снимок конфигурации передаётся через
/// stdin, вывод уходит в пару датаграммных сокетов.
public final class FoundationProcessLauncher: ProcessLauncher {
    public init() {}

    public func launch(
        _ request: ProcessLaunchRequest,
        output: any OutputConsumer,
        onTermination: @escaping @Sendable (ProcessTermination) -> Void
    ) throws(ProcessLaunchFailure) -> LaunchedProcess {
        let pair: OutputSocketPair
        switch OutputSocketPair.make() {
        case .success(let value): pair = value
        case .failure(let failure):
            throw ProcessLaunchFailure(error: SystemErrorInfo(category: .posix, code: failure.systemErrorCode))
        }
        let reader = OutputReader(descriptor: pair.applicationEnd, consumer: output)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: request.executablePath)
        process.arguments = request.arguments
        process.environment = request.environment
        process.currentDirectoryURL = URL(fileURLWithPath: request.workingDirectory, isDirectory: true)
        let input = Pipe()
        process.standardInput = input
        let processEnd = FileHandle(fileDescriptor: pair.processEnd, closeOnDealloc: false)
        process.standardOutput = processEnd
        process.standardError = processEnd
        process.terminationHandler = { finished in
            // Причина сообщается сразу. Читатель дочитывает очередь вывода, закрывает
            // сокет и сообщает конец вывода отдельно: он может стоять за медленной
            // записью лога, и ждать его супервизор не должен. Обработчик завершения
            // тоже его не ждёт.
            onTermination(Self.termination(of: finished))
            // Приоритет обычный: дочитывание не должно откладываться под нагрузкой.
            DispatchQueue.global().async { reader.finish() }
            Unmanaged.passUnretained(finished).release()
        }

        // Объект процесса живёт до обработчика завершения.
        let retained = Unmanaged.passRetained(process)
        do {
            try process.run()
        } catch {
            retained.release()
            pair.closeProcessEnd()
            reader.discard()
            throw ProcessLaunchFailure(error: SystemErrorInfo(error))
        }
        let pid = process.processIdentifier

        // После запуска конец процесса нужен только процессу.
        pair.closeProcessEnd()
        reader.start()

        // Снимок записывается не в вызывающем потоке: он может быть больше буфера канала.
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        let snapshot = request.standardInput
        DispatchQueue.global(qos: .userInitiated).async {
            try? writer.write(contentsOf: snapshot)
            try? writer.close()
        }
        return LaunchedProcess(pid: pid, outputDiagnostic: pair.diagnostic)
    }

    private static func termination(of process: Process) -> ProcessTermination {
        switch process.terminationReason {
        case .exit: .exited(code: process.terminationStatus)
        case .uncaughtSignal: .signaled(signal: process.terminationStatus)
        @unknown default: .unknown
        }
    }
}
