import Foundation
import Synchronization
import WireproxyCore

/// Чтение вывода процесса с конца приложения по событию готовности (R-07):
/// без опроса по таймеру и не в главном потоке. За одно событие очередь
/// вычитывается до конца; каждая датаграмма читается в один повторно
/// используемый буфер длиной с транспортный предел и потому не усекается.
public final class OutputReader: Sendable {
    private let descriptor: Int32
    private let datagramLimit: Int
    private let consumer: any OutputConsumer
    private let queue = DispatchQueue(label: "local.wireproxy-manager.process-output")
    private let source: any DispatchSourceRead
    private let state = Mutex(State())

    private struct State {
        var started = false
        var finished = false
    }

    public init(descriptor: Int32, datagramLimit: Int = OutputSocketPair.requestedSendBuffer, consumer: any OutputConsumer) {
        self.descriptor = descriptor
        self.datagramLimit = datagramLimit
        self.consumer = consumer
        source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: datagramLimit, alignment: 1)
        let fileDescriptor = descriptor
        source.setEventHandler { [consumer] in
            Self.drain(fileDescriptor, into: buffer, consumer: consumer)
        }
        // Сокет и буфер освобождаются, когда источник событий снят.
        source.setCancelHandler {
            Darwin.close(fileDescriptor)
            buffer.deallocate()
        }
        drainBuffer = buffer
    }

    /// Буфер чтения; используется только в очереди читателя.
    private nonisolated(unsafe) let drainBuffer: UnsafeMutableRawBufferPointer

    /// Начинает чтение.
    public func start() {
        let first = state.withLock { state -> Bool in
            defer { state.started = true }
            return !state.started && !state.finished
        }
        if first { source.resume() }
    }

    /// Процесс завершился: очередь вычитывается до опустошения, сокет
    /// закрывается, потребитель получает конец вывода. Повторный вызов ничего не делает.
    public func finish() {
        close(notifyingConsumer: true)
    }

    /// Процесс не запустился: сокет закрывается, потребитель ничего не получает.
    public func discard() {
        close(notifyingConsumer: false)
    }

    private func close(notifyingConsumer: Bool) {
        let (first, wasStarted) = state.withLock { state -> (Bool, Bool) in
            defer { state.finished = true }
            return (!state.finished, state.started)
        }
        guard first else { return }
        queue.sync {
            Self.drain(descriptor, into: drainBuffer, consumer: consumer)
            // Источник, который не запускали, перед снятием нужно запустить.
            if !wasStarted { source.resume() }
            source.cancel()
            if notifyingConsumer { consumer.outputEnded() }
        }
    }

    private static func drain(_ descriptor: Int32, into buffer: UnsafeMutableRawBufferPointer, consumer: any OutputConsumer) {
        while true {
            let count = recv(descriptor, buffer.baseAddress, buffer.count, MSG_DONTWAIT)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            consumer.consume(datagram: UnsafeRawBufferPointer(rebasing: buffer[0..<count]))
        }
    }
}

/// Потребитель, который читает вывод процесса и отбрасывает его (R-07).
/// Приложение с историей 3 пользуется `LogPipeline`; этот потребитель — для
/// сборок и тестов без хранилища логов.
public struct DiscardingOutputConsumer: OutputConsumer {
    public init() {}

    public func consume(datagram: UnsafeRawBufferPointer) {}

    public func outputEnded() {}
}

extension OutputReader: StoredStateReporting {
    /// Начато ли и окончено ли чтение (R-19): по одному значению.
    public var storedState: [(name: String, value: Any)] {
        state.withLock { [("started", $0.started), ("finished", $0.finished)] }
    }
}
