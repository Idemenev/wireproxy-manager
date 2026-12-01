import Foundation
import WireproxyCore

/// Безымянная пара датаграммных сокетов для вывода управляемого процесса (R-07).
/// Один конец получает процесс как stdout и stderr, второй остаётся у приложения.
public struct OutputSocketPair: Sendable {
    /// Запрошенный буфер отправки на конце процесса: предел одного вызова записи.
    public static let requestedSendBuffer = 131_072
    /// Запрошенный приёмный буфер на конце приложения.
    public static let requestedReceiveBuffer = 4 * 1_048_576

    public let applicationEnd: Int32
    public let processEnd: Int32
    public let requestedSendBuffer: Int
    public let requestedReceiveBuffer: Int
    /// Фактические размеры, прочитанные обратно после установки.
    public let actualSendBuffer: Int
    public let actualReceiveBuffer: Int

    /// Система дала буфер меньше запрошенного: запуск продолжается с фактическим значением.
    public var isSmallerThanRequested: Bool {
        actualSendBuffer < requestedSendBuffer || actualReceiveBuffer < requestedReceiveBuffer
    }

    /// Запись приложения о меньшем буфере либо `nil`.
    public var diagnostic: DiagnosticMessage? {
        isSmallerThanRequested ? .outputBufferSmallerThanRequested : nil
    }

    /// Установка `FD_CLOEXEC` передаётся параметром, чтобы тесты могли
    /// проверить поведение при её отказе.
    public static func make(
        requestedSendBuffer: Int = requestedSendBuffer, requestedReceiveBuffer: Int = requestedReceiveBuffer,
        closeOnExec: (Int32) -> Int32? = { OutputSocketPair.setCloseOnExec($0) }
    ) -> Result<OutputSocketPair, AppDirectoryFailure> {
        var descriptors: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &descriptors) == 0 else {
            return .failure(AppDirectoryFailure(systemErrorCode: errno))
        }
        let application = descriptors[0]
        let process = descriptors[1]
        // Конец приложения не наследуется процессами и читается без ожидания.
        // Без этих свойств пара непригодна: оба дескриптора закрываются.
        let failure = closeOnExec(application) ?? closeOnExec(process) ?? setNonBlocking(application)
        if let failure {
            close(application)
            close(process)
            return .failure(AppDirectoryFailure(systemErrorCode: failure))
        }

        // Если система отклоняет запрошенный размер, остаётся фактический.
        setBuffer(process, SO_SNDBUF, requestedSendBuffer)
        setBuffer(application, SO_RCVBUF, requestedReceiveBuffer)
        return .success(
            OutputSocketPair(
                applicationEnd: application, processEnd: process,
                requestedSendBuffer: requestedSendBuffer, requestedReceiveBuffer: requestedReceiveBuffer,
                actualSendBuffer: buffer(process, SO_SNDBUF), actualReceiveBuffer: buffer(application, SO_RCVBUF)))
    }

    /// Запрещает наследование дескриптора; возвращает код ошибки либо `nil`.
    public static func setCloseOnExec(_ descriptor: Int32) -> Int32? {
        fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 ? nil : errno
    }

    /// Переводит дескриптор в режим без ожидания; возвращает код ошибки либо `nil`.
    private static func setNonBlocking(_ descriptor: Int32) -> Int32? {
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else { return errno }
        return nil
    }

    private static func setBuffer(_ descriptor: Int32, _ option: Int32, _ size: Int) {
        var value = Int32(clamping: size)
        _ = setsockopt(descriptor, SOL_SOCKET, option, &value, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func buffer(_ descriptor: Int32, _ option: Int32) -> Int {
        var value: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(descriptor, SOL_SOCKET, option, &value, &length) == 0 else { return 0 }
        return Int(value)
    }

    /// Закрывает конец процесса в приложении: после запуска он нужен только процессу.
    public func closeProcessEnd() {
        close(processEnd)
    }
}
