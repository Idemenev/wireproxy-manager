import Darwin

/// Структура события ядра.
private typealias KernelEvent = kevent

/// Вызов `kevent`: функция и структура носят одно имя, тип ссылки выбирает функцию.
private let systemEvents: @Sendable (Int32, UnsafePointer<kevent>?, Int32, UnsafeMutablePointer<kevent>?, Int32, UnsafePointer<timespec>?) -> Int32 =
    kevent

/// Однопоточный цикл событий на `kqueue`: чтение каналов, сигналы,
/// завершение процесса, таймер. Сигналы, за которыми он следит, не
/// прерывают процесс: их действие — «игнорировать», событие приходит в цикл.
final class EventLoop {
    enum Event: Equatable {
        case readable(Int32)
        case signal(Int32)
        case exited(Int32)
        case timer(UInt)
    }

    private let queue = kqueue()

    deinit { close(queue) }

    @discardableResult
    private func change(_ ident: UInt, _ filter: Int32, _ flags: Int32, fflags: UInt32 = 0, data: Int = 0) -> Bool {
        var item = KernelEvent(ident: ident, filter: Int16(filter), flags: UInt16(flags), fflags: fflags, data: data, udata: nil)
        return systemEvents(queue, &item, 1, nil, 0, nil) == 0
    }

    func read(_ descriptor: Int32) {
        change(UInt(descriptor), EVFILT_READ, EV_ADD)
    }

    func ignore(_ descriptor: Int32) {
        change(UInt(descriptor), EVFILT_READ, EV_DELETE)
    }

    func signal(_ number: Int32) {
        Darwin.signal(number, SIG_IGN)
        change(UInt(number), EVFILT_SIGNAL, EV_ADD)
    }

    /// Следит за завершением процесса; `false` — процесса уже нет.
    func exit(of pid: Int32) -> Bool {
        change(UInt(pid), EVFILT_PROC, EV_ADD, fflags: UInt32(NOTE_EXIT))
    }

    func timer(_ id: UInt, after nanoseconds: UInt64) {
        change(id, EVFILT_TIMER, EV_ADD | EV_ONESHOT, fflags: UInt32(NOTE_NSECONDS), data: Int(nanoseconds))
    }

    /// Ждёт события; `nil` — истёк срок ожидания.
    func next(timeout nanoseconds: UInt64? = nil) -> [Event] {
        var items = [KernelEvent](repeating: KernelEvent(), count: 8)
        var limit = timespec(tv_sec: Int(nanoseconds ?? 0) / 1_000_000_000, tv_nsec: Int(nanoseconds ?? 0) % 1_000_000_000)
        let count = items.withUnsafeMutableBufferPointer { buffer in
            nanoseconds == nil
                ? systemEvents(queue, nil, 0, buffer.baseAddress, Int32(buffer.count), nil)
                : withUnsafePointer(to: &limit) { systemEvents(queue, nil, 0, buffer.baseAddress, Int32(buffer.count), $0) }
        }
        guard count > 0 else { return [] }
        return items[0..<Int(count)].compactMap { item in
            switch Int32(item.filter) {
            case EVFILT_READ: return .readable(Int32(item.ident))
            case EVFILT_SIGNAL: return .signal(Int32(item.ident))
            case EVFILT_PROC: return .exited(Int32(item.ident))
            case EVFILT_TIMER: return .timer(item.ident)
            default: return nil
            }
        }
    }
}

/// Строки из канала: читает доступное и отдаёт целые строки.
final class LineReader {
    let descriptor: Int32
    private var pending: [UInt8] = []
    private(set) var isFinished = false

    init(_ descriptor: Int32) {
        self.descriptor = descriptor
    }

    /// Читает доступное; конец канала отмечается признаком.
    func take() -> [String] {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        if count < 0, errno == EINTR || errno == EAGAIN { return [] }
        if count <= 0 {
            isFinished = true
            let rest = pending.isEmpty ? [] : [String(decoding: pending, as: UTF8.self)]
            pending = []
            return rest
        }
        pending += buffer[0..<count]
        var lines: [String] = []
        while let end = pending.firstIndex(of: 10) {
            lines.append(String(decoding: pending[..<end], as: UTF8.self))
            pending.removeSubrange(...end)
        }
        return lines
    }
}
