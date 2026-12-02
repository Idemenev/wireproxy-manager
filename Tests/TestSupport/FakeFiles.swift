import Foundation
import Synchronization
import WireproxyCore

/// Подставное чтение файлов конфигурации: содержимое и отказы задаёт тест.
public final class FakeConfigFileReader: ConfigFileReader {
    private struct State {
        var results: [String: [Result<ConfigFileContent, ConfigFileFailure>]] = [:]
        var reads: [String] = []
        var onRead: (@Sendable (String) -> Void)?
    }

    private let state = Mutex(State())

    public init() {}

    /// Файл с этим содержимым; `inode` меняют, чтобы изобразить замену файла.
    public func setFile(_ text: String, at path: String, device: UInt64 = 1, inode: UInt64 = 100) {
        let content = ConfigFileContent(path: path, device: device, inode: inode, data: Data(text.utf8))
        state.withLock { $0.results[path] = [.success(content)] }
    }

    /// Последовательность исходов чтения; последний повторяется.
    public func setResults(_ results: [Result<ConfigFileContent, ConfigFileFailure>], at path: String) {
        state.withLock { $0.results[path] = results }
    }

    /// Вызывается перед каждым чтением: тест может, например, приостановить его.
    public func onRead(_ handler: (@Sendable (String) -> Void)?) {
        state.withLock { $0.onRead = handler }
    }

    /// Пути в порядке чтения.
    public var reads: [String] { state.withLock { $0.reads } }

    public func read(path: String) -> Result<ConfigFileContent, ConfigFileFailure> {
        state.withLock { $0.onRead }?(path)
        return state.withLock { state in
            state.reads.append(path)
            guard var queue = state.results[path], let first = queue.first else {
                return .failure(.missingOrUnreadable)
            }
            if queue.count > 1 {
                queue.removeFirst()
                state.results[path] = queue
            }
            return first
        }
    }
}

/// Управляемая пауза: взведённая пауза останавливает первый дошедший до неё
/// вызов, пока тест его не отпустит. Так тест подаёт событие в точно
/// известный момент чужой операции.
public final class Pause: Sendable {
    private struct State {
        var isArmed = false
        var isEntered = false
    }

    private let state = Mutex(State())
    private let released = DispatchSemaphore(value: 0)

    public init() {}

    /// Следующий вызов `hit` остановится.
    public func arm() {
        state.withLock { $0.isArmed = true }
    }

    /// Вызов остановлен на паузе и ждёт `release`.
    public var isEntered: Bool { state.withLock { $0.isEntered } }

    /// Точка паузы в подставном порте.
    public func hit() {
        let stops = state.withLock { state -> Bool in
            guard state.isArmed else { return false }
            state.isArmed = false
            state.isEntered = true
            return true
        }
        if stops { released.wait() }
    }

    /// Отпускает остановленный вызов.
    public func release() {
        let wasEntered = state.withLock { state -> Bool in
            defer { state.isEntered = false }
            return state.isEntered
        }
        if wasEntered { released.signal() }
    }
}

/// Признак, который тест выставляет из перехвата: например, отмена запуска.
public final class Flag: Sendable {
    private let value = Mutex(false)

    public init() {}

    public var isSet: Bool { value.withLock { $0 } }

    public func set() {
        value.withLock { $0 = true }
    }
}
