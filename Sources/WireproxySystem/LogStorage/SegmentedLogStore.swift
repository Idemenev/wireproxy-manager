import Darwin
import Foundation
import Synchronization
import WireproxyCore

/// Место записи в хранилище: номер сегмента и смещение конца записи в нём.
/// Номера сегментов только растут, поэтому более поздняя запись имеет большее
/// место. Это не счётчик: место выводится из уже хранимых размеров сегментов.
public struct LogPosition: Sendable, Comparable {
    public var segment: Int
    public var offset: Int

    public init(segment: Int, offset: Int) {
        self.segment = segment
        self.offset = offset
    }

    public static func < (left: LogPosition, right: LogPosition) -> Bool {
        (left.segment, left.offset) < (right.segment, right.offset)
    }
}

/// Событие хранилища для открытого окна логов.
public enum LogStoreEvent: Sendable {
    /// Запись сохранена; место — её конец в хранилище.
    case appended(StoredLogRecord, LogPosition)
    /// Сегменты удалены ради пределов хранения, даже если новая запись затем
    /// отклонена: показанные записи могли устареть.
    case segmentsRemoved
}

/// Хранилище логов (R-14, FR-033 — FR-036; contracts/storage.md, «Сегмент
/// лога»): сегменты JSONL до 1 000 000 байт, всего до 10 000 000 байт, при
/// нехватке места удаляется сегмент с наименьшим номером. Чтение и запись —
/// только после успешной проверки защиты; при недоступном хранилище записи
/// отбрасываются, а чтение ничего не возвращает. Отказ записи на работу
/// управляемого процесса не влияет: запись просто не добавляется.
public final class SegmentedLogStore: LogStore, Sendable {
    public static let segmentLimit = 1_000_000
    public static let totalLimit = 10_000_000
    /// Сегментов не больше: десять полных и текущий (data-model.md, опись в памяти).
    public static let segmentCountLimit = 11

    public let state: LogStoreState

    /// Дескриптор проверенного каталога `Logs/`; −1, если хранилище недоступно.
    private let directory: Int32
    /// Хранилище приведено к пределам при создании: только тогда в него пишется.
    private let isWritable: Bool
    private let onChange: @Sendable (LogStoreEvent) -> Void
    private let files: FileOperations

    /// Запись в файл и усечение файла: системные вызовы; тесты подставляют отказ.
    package struct FileOperations: Sendable {
        package var write: @Sendable (Int32, UnsafeRawBufferPointer) -> Int
        package var truncate: @Sendable (Int32, off_t) -> Int32

        package static let system = FileOperations(
            write: { Darwin.write($0, $1.baseAddress, $1.count) }, truncate: { Darwin.ftruncate($0, $1) })

        package init(write: @escaping @Sendable (Int32, UnsafeRawBufferPointer) -> Int, truncate: @escaping @Sendable (Int32, off_t) -> Int32) {
            self.write = write
            self.truncate = truncate
        }
    }

    /// Сегменты по возрастанию номера, дескриптор последнего, открытого для
    /// дописывания, и признак, что запись выключена до следующего запуска.
    struct Storage {
        var segments: [StorageProtection.Segment] = []
        var current: Int32 = -1
        var isStopped = false
    }

    private let storage = Mutex(Storage())

    /// `onChange` получает каждую сохранённую запись с её местом и сообщение об
    /// удалении сегментов — так окно логов дополняется и обновляется. Вызывается
    /// под блокировкой хранилища: получатель только ставит событие в очередь.
    public convenience init(logs: URL, onChange: @escaping @Sendable (LogStoreEvent) -> Void = { _ in }) {
        self.init(logs: logs, files: .system, onChange: onChange)
    }

    package init(logs: URL, files: FileOperations, onChange: @escaping @Sendable (LogStoreEvent) -> Void = { _ in }) {
        self.onChange = onChange
        self.files = files
        guard let secured = StorageProtection.open(logs) else {
            state = .unavailable
            directory = -1
            isWritable = false
            return
        }
        state = .available
        directory = secured.directory
        // Хранилище, оставшееся сверх пределов, приводится к ним сразу: сегмент
        // больше 1 000 000 байт удаляется, затем старейшие — пока сумма больше
        // 10 000 000 байт либо сегментов больше 11. Если удалить не удалось,
        // пределы не обеспечить: запись не продолжается, чтение — да.
        var segments = secured.segments
        var writable = true
        for oversized in segments where oversized.size > Self.segmentLimit {
            if Self.remove(oversized, in: secured.directory) { segments.removeAll { $0.name == oversized.name } } else { writable = false }
        }
        while writable, segments.reduce(0, { $0 + $1.size }) > Self.totalLimit || segments.count > Self.segmentCountLimit {
            if Self.remove(segments[0], in: secured.directory) { segments.removeFirst() } else { writable = false }
        }
        isWritable = writable
        storage.withLock { $0.segments = segments }
    }

    deinit {
        storage.withLock { if $0.current >= 0 { close($0.current) } }
        if directory >= 0 { close(directory) }
    }

    public func appendOutputLine(_ line: Data, receivedAt: Date) {
        append(LogRecord(timestamp: receivedAt, source: .wireproxy, text: line))
    }

    public func appendMessage(_ message: DiagnosticMessage, createdAt: Date) {
        append(LogRecord(timestamp: createdAt, source: .manager, text: Data(MessageCatalogue.text(for: message).utf8)))
    }

    /// Последние записи, не больше `limit`, от старых к новым, и место конца
    /// хранилища на момент снимка: записи с большим местом в снимок не попали.
    /// Сегменты читаются в границах размеров на момент снимка, поэтому запись,
    /// добавляемая во время чтения, в снимок не входит.
    public func snapshot(limit: Int) -> (records: [StoredLogRecord], through: LogPosition) {
        let segments = state == .available ? storage.withLock { $0.segments } : []
        let through = LogPosition(segment: segments.last?.number ?? 0, offset: segments.last?.size ?? 0)
        guard limit > 0 else { return ([], through) }
        var records: [StoredLogRecord] = []
        for segment in segments.reversed() where records.count < limit {
            // Сегмент, удалённый во время чтения, пропускается: его записи старше остальных.
            guard let data = readTail(of: segment) else { continue }
            let lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
            // Строка длиннее предела записи записью быть не может и не разбирается.
            let parsed = lines.compactMap { $0.count < LogRecord.limit ? LogRecord.decode(Data($0)) : nil }
            records = Array((parsed + records).suffix(limit))
        }
        return (records, through)
    }

    /// Последние записи, не больше `limit`, от старых к новым. Повреждённые строки пропускаются.
    public func latestRecords(limit: Int) -> [StoredLogRecord] {
        snapshot(limit: limit).records
    }

    /// Добавляет запись целиком или не добавляет вовсе. О событиях сообщается
    /// под той же блокировкой: их порядок совпадает с порядком изменений.
    private func append(_ record: LogRecord) {
        guard state == .available, isWritable else { return }
        let line = record.encodedLine()
        storage.withLock { storage in
            guard !storage.isStopped else { return }
            var removed = false
            let written = write(line, to: &storage, removed: &removed)
            if removed { onChange(.segmentsRemoved) }
            guard written, let last = storage.segments.last, let stored = LogRecord.decode(line.dropLast()) else { return }
            onChange(.appended(stored, LogPosition(segment: last.number, offset: last.size)))
        }
    }

    /// Полный размер записи — с разделителем после оборванной строки — и место
    /// для неё определяются до изменения файлов. Если места не освободить,
    /// запись теряется, а хранилище не растёт.
    private func write(_ line: Data, to storage: inout Storage, removed: inout Bool) -> Bool {
        // Куда: в последний сегмент, если запись вместе с разделителем в нём поместится.
        var separator = Data()
        var reuse = false
        if let last = storage.segments.last {
            // Открытый сегмент кончается переводом строки: в него пишутся только целые строки.
            if let needed = storage.current >= 0 ? Data() : separatorNeeded(after: last),
                last.size + needed.count + line.count <= Self.segmentLimit, ensureOpen(last, in: &storage)
            {
                separator = needed
                reuse = true
            }
        }
        if !reuse { closeCurrent(&storage) }

        // Место: сумма и число сегментов вместе с новой записью — в пределах.
        // Сегмент, в который пишется запись, не удаляется.
        let added = separator.count + line.count
        var total = storage.segments.reduce(0) { $0 + $1.size }
        while total + added > Self.totalLimit || (!reuse && storage.segments.count + 1 > Self.segmentCountLimit) {
            guard storage.segments.count > (reuse ? 1 : 0), Self.remove(storage.segments[0], in: directory) else { return false }
            total -= storage.segments.removeFirst().size
            removed = true
        }
        if !reuse, !createSegment(in: &storage) { return false }

        // Разделитель и запись — одним целым; при отказе сегмент возвращается к прежнему размеру.
        let index = storage.segments.count - 1
        let size = storage.segments[index].size
        guard writeAll(separator + line, to: storage.current) else {
            // Часть записи легла и не убрана: размер сегмента неизвестен, учёт
            // недостоверен — запись выключается до следующего запуска приложения.
            if files.truncate(storage.current, off_t(size)) != 0 {
                closeCurrent(&storage)
                storage.isStopped = true
            }
            return false
        }
        storage.segments[index].size = size + added
        return true
    }

    /// Удаляет сегмент; `true` — его больше нет на диске.
    private static func remove(_ segment: StorageProtection.Segment, in directory: Int32) -> Bool {
        unlinkat(directory, segment.name, 0) == 0 || errno == ENOENT
    }

    private func closeCurrent(_ storage: inout Storage) {
        if storage.current >= 0 { close(storage.current) }
        storage.current = -1
    }

    /// Последний сегмент открыт для дописывания и проверен.
    private func ensureOpen(_ last: StorageProtection.Segment, in storage: inout Storage) -> Bool {
        guard storage.current < 0 else { return true }
        let file = openat(directory, last.name, O_WRONLY | O_APPEND | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return false }
        guard StorageProtection.secure(descriptor: file, mode: StorageProtection.segmentMode) else {
            close(file)
            return false
        }
        storage.current = file
        return true
    }

    /// Создаёт следующий сегмент и открывает его для дописывания.
    private func createSegment(in storage: inout Storage) -> Bool {
        let number = (storage.segments.last?.number ?? 0) + 1
        let name = StorageProtection.name(number)
        let file = openat(directory, name, O_WRONLY | O_APPEND | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, StorageProtection.segmentMode)
        guard file >= 0 else { return false }
        // Новый сегмент проверяется сразу: наследуемый список доступа каталога снимается до записи.
        guard StorageProtection.secure(descriptor: file, mode: StorageProtection.segmentMode) else {
            close(file)
            unlinkat(directory, name, 0)
            return false
        }
        storage.segments.append(StorageProtection.Segment(name: name, number: number, size: 0))
        storage.current = file
        return true
    }

    /// Перевод строки, который завершит оборванную запись в конце сегмента,
    /// чтобы следующая запись читалась; пусто — сегмент кончается переводом
    /// строки. `nil` — последний байт прочитать не удалось.
    private func separatorNeeded(after segment: StorageProtection.Segment) -> Data? {
        guard segment.size > 0 else { return Data() }
        let file = openat(directory, segment.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var last: UInt8 = 0
        guard pread(file, &last, 1, off_t(segment.size - 1)) == 1 else { return nil }
        return last == 0x0A ? Data() : Data([0x0A])
    }

    private func writeAll(_ data: Data, to file: Int32) -> Bool {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = files.write(file, UnsafeRawBufferPointer(rebasing: buffer[offset...]))
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += count
            }
            return true
        }
    }


    /// Конец сегмента в границах его размера на момент снимка — не больше
    /// 1 000 000 байт: сегмент больше предела целиком не читается, а его
    /// начало, оборванное этой границей, отбрасывается до первого перевода
    /// строки. `nil` — сегмента нет или он не читается.
    private func readTail(of segment: StorageProtection.Segment) -> Data? {
        let file = openat(directory, segment.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        let start = max(0, segment.size - Self.segmentLimit)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while data.count < segment.size - start {
            let count = pread(file, &buffer, min(buffer.count, segment.size - start - data.count), off_t(start + data.count))
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { break }
            data.append(buffer, count: count)
        }
        if start > 0, let newline = data.firstIndex(of: 0x0A) { data.removeSubrange(data.startIndex...newline) }
        return data
    }
}

extension SegmentedLogStore: StoredStateReporting {
    /// Сегменты и открытый для дописывания сегмент (R-19).
    public var storedState: [(name: String, value: Any)] {
        storage.withLock { [("segments", $0.segments), ("current", $0.current), ("isStopped", $0.isStopped)] }
    }
}
