import Foundation
import Synchronization
import WireproxyCore

/// Подставное чтение файлов конфигурации: содержимое и отказы задаёт тест.
public final class FakeConfigFileReader: ConfigFileReader {
    private struct State {
        var results: [String: [Result<ConfigFileContent, ConfigFileFailure>]] = [:]
        var reads: [String] = []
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

    /// Пути в порядке чтения.
    public var reads: [String] { state.withLock { $0.reads } }

    public func read(path: String) -> Result<ConfigFileContent, ConfigFileFailure> {
        state.withLock { state in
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
