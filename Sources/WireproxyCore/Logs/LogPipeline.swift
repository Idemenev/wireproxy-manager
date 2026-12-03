import Foundation
import Synchronization

/// Конвейер вывода управляемого процесса (R-14): датаграммы из порта
/// `OutputConsumer` собираются в строки и сохраняются записями с источником
/// `wireproxy` без изменения текста. Один конвейер — на один запущенный
/// процесс. При недоступном хранилище вывод по-прежнему читается читателем, а
/// здесь отбрасывается без сборки строк. Запись в хранилище не ждёт ничего,
/// кроме своего файла, и на процесс не влияет: отказ записи только теряет запись.
public final class LogPipeline: OutputConsumer {
    private let store: any LogStore
    private let state: LogStoreState
    private let clock: any AppClock
    private let assembler = Mutex<LineAssembler>(LineAssembler())

    public init(store: any LogStore, state: LogStoreState, clock: any AppClock) {
        self.store = store
        self.state = state
        self.clock = clock
    }

    public func consume(datagram: UnsafeRawBufferPointer) {
        guard state == .available else { return }
        save(assembler.withLock { $0.append(datagram) })
    }

    public func outputEnded() {
        guard state == .available else { return }
        save(assembler.withLock { $0.finish() })
    }

    private func save(_ lines: [LineAssembler.Line]) {
        guard !lines.isEmpty else { return }
        let receivedAt = clock.wallTime()
        for line in lines {
            switch line {
            case .text(let text): store.appendOutputLine(text, receivedAt: receivedAt)
            case .omitted: store.appendOutputLine(Data(LineAssembler.omittedText.utf8), receivedAt: receivedAt)
            }
        }
    }
}

extension LogPipeline: StoredStateReporting {
    /// Сборщик строк текущего процесса (R-19): начало строки до 65 536 байт и признак пропуска.
    public var storedState: [(name: String, value: Any)] {
        assembler.withLock { [("assembler", $0)] }
    }
}
