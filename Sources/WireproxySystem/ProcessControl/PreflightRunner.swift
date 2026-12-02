import Foundation
import Synchronization
import WireproxyCore

/// Предварительная проверка снимка процессом `wireproxy -n -c /dev/stdin`
/// (R-06, contracts/process-launch.md, «Предварительная проверка»).
///
/// Отдельный кратковременный процесс с отдельным каналом вывода: с парой
/// сокетов управляемого процесса и с хранилищем логов он не связан. Вывод
/// читается до конца и отбрасывается; в памяти остаются только первые 64
/// байта — для сравнения с `Config OK`. Записи экземпляра для него нет.
///
/// Процесс проверки остаётся под наблюдением до подтверждённого завершения:
/// пока оно не подтверждено, новая проверка не запускается.
public final class SystemPreflightRunner: PreflightRunner {
    /// Предел времени процесса проверки.
    public static let timeLimit: TimeInterval = 10
    /// Сколько после сигнала ждётся подтверждение завершения, прежде чем вызов вернётся.
    private static let confirmationLimit: TimeInterval = 2

    /// Что остаётся от вывода процесса проверки: начало и полный объём.
    public struct OutputSummary: Sendable {
        /// Сколько байт вывода остаётся в памяти.
        public static let keptBytes = 64

        public private(set) var head: [UInt8] = []
        public private(set) var total = 0

        public init() {}

        /// Учитывает очередную часть вывода: сверх первых 64 байт сохраняется только объём.
        public mutating func append(_ bytes: UnsafeRawBufferPointer) {
            let missing = Self.keptBytes - head.count
            if missing > 0 { head.append(contentsOf: bytes.prefix(missing)) }
            total += bytes.count
        }

        /// Вывод из одной строки `Config OK`: с переводом строки в конце либо без него.
        public var isConfigOK: Bool {
            let accepted = Array("Config OK".utf8)
            return head.starts(with: accepted)
                && (total == accepted.count || (total == accepted.count + 1 && head.last == 0x0A))
        }
    }

    private let timeLimit: TimeInterval
    private let inspector: any ProcessInspector
    private let sender: any SignalSender
    /// Процесс проверки запущен, и его завершение ещё не подтверждено.
    private let busy = Mutex(false)
    /// Подтверждённый токен идущего процесса проверки: по нему проверка отменяется.
    private let current = Mutex<ProcessToken?>(nil)

    /// Источник токена и отправка сигнала передаются параметрами, чтобы тесты
    /// могли проверить поведение при недоступном токене и отказе отправки.
    public init(
        timeLimit: TimeInterval = SystemPreflightRunner.timeLimit, inspector: any ProcessInspector = SystemProcessInspector(),
        sender: any SignalSender = AuditTokenSignalSender()
    ) {
        self.timeLimit = timeLimit
        self.inspector = inspector
        self.sender = sender
    }

    /// Завершение прежнего процесса проверки ещё не подтверждено.
    public var isBusy: Bool { busy.withLock { $0 } }

    /// Завершает идущий процесс проверки сигналом по его токену (FR-066). Без
    /// подтверждённого токена сигнал не отправляется: отмену, пришедшую до
    /// получения токена, учитывает сам вызов `run` по признаку `isCancelled`.
    public func cancel() {
        guard let token = current.withLock({ $0 }) else { return }
        _ = sender.send(.kill, to: token)
    }

    public func run(_ request: PreflightRequest, isCancelled: @Sendable () -> Bool) -> PreflightResult {
        // Одновременно существует не больше одного процесса проверки.
        let acquired = busy.withLock { isBusy -> Bool in
            defer { isBusy = true }
            return !isBusy
        }
        guard acquired else { return .notStarted(nil) }
        // Запуск отменён до начала проверки: её процесс не запускается (FR-066).
        if isCancelled() {
            busy.withLock { $0 = false }
            return .notStarted(nil)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: request.executablePath)
        process.arguments = ["-n", "-c", "/dev/stdin"]
        process.environment = request.environment
        process.currentDirectoryURL = URL(fileURLWithPath: request.workingDirectory, isDirectory: true)
        let input = Pipe()
        let channel = Pipe()
        process.standardInput = input
        process.standardOutput = channel
        process.standardError = channel
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { finished in
            // Завершение подтверждено событием: следующая проверка разрешена.
            self.current.withLock { $0 = nil }
            self.busy.withLock { $0 = false }
            exited.signal()
            Unmanaged.passUnretained(finished).release()
        }

        // Объект процесса живёт до обработчика завершения, даже если вызов вернулся раньше.
        let retained = Unmanaged.passRetained(process)
        do {
            try process.run()
        } catch {
            retained.release()
            busy.withLock { $0 = false }
            return .notStarted(SystemErrorInfo(error))
        }
        // Токен подтверждён, если после его получения процесс всё ещё работает:
        // всё это время PID принадлежал именно ему.
        var token = try? inspector.token(forPID: process.processIdentifier).get()
        if !process.isRunning { token = nil }
        current.withLock { $0 = process.isRunning ? token : nil }
        // Отмена могла прийти, пока токен ещё не был известен: тогда `cancel`
        // сигнал не отправил. Признак проверяется после сохранения токена,
        // поэтому отмену видит либо эта проверка, либо `cancel`.
        if isCancelled(), let token, process.isRunning {
            _ = sender.send(.kill, to: token)
        }
        // Свой конец канала на запись закрывается: конец вывода наступит с завершением процесса.
        try? channel.fileHandleForWriting.close()

        // Снимок записывается не в вызывающем потоке: он может быть больше буфера канала.
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        let snapshot = request.snapshot
        DispatchQueue.global(qos: .userInitiated).async {
            try? writer.write(contentsOf: snapshot)
            try? writer.close()
        }

        // Вывод читается до конца, чтобы процесс не остановился на записи, и отбрасывается.
        let output = Mutex(OutputSummary())
        let drained = DispatchSemaphore(value: 0)
        let reading = channel.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async {
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = read(reading.fileDescriptor, &buffer, buffer.count)
                if count < 0, errno == EINTR { continue }
                if count <= 0 { break }
                buffer.withUnsafeBytes { bytes in
                    output.withLock { $0.append(UnsafeRawBufferPointer(rebasing: bytes[..<count])) }
                }
            }
            drained.signal()
        }

        guard exited.wait(timeout: .now() + timeLimit) == .success else {
            // Сигнал — только по подтверждённому токену экземпляра (R-08). Без
            // токена и при отказе отправки сигнала нет: процесс остаётся под
            // наблюдением, и до его завершения новая проверка не запускается.
            if let token {
                switch sender.send(.kill, to: token) {
                case .delivered, .noSuchProcess: _ = exited.wait(timeout: .now() + Self.confirmationLimit)
                case .failed: break
                }
            }
            return .timedOut
        }
        let complete = drained.wait(timeout: .now() + Self.confirmationLimit) == .success

        let status = process.terminationStatus
        if process.terminationReason == .uncaughtSignal { return .rejected(.signal(status)) }
        let isAccepted = complete && status == 0 && output.withLock { $0.isConfigOK }
        return isAccepted ? .accepted : .rejected(.exitCode(status))
    }
}

extension SystemPreflightRunner: StoredStateReporting {
    /// Идёт ли процесс проверки и его токен (R-19): по одному значению.
    public var storedState: [(name: String, value: Any)] {
        [("busy", isBusy), ("current", current.withLock { $0 } as Any)]
    }
}
