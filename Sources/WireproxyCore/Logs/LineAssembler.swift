import Foundation

/// Сборщик строк вывода управляемого процесса (R-14; data-model.md
/// `LineAssembler.pending`, `LineAssembler.skipping`). Данные датаграмм
/// дописываются к началу строки; каждая строка, завершённая переводом строки,
/// становится записью. Текст не изменяется. Память ограничена пределом записи.
public struct LineAssembler: Sendable {
    /// Наибольшая длина собираемой строки, байты (FR-035).
    public static let limit = 65_536
    /// Замена слишком длинной строки (FR-035).
    public static let omittedText = "Log entry omitted: size limit exceeded."

    /// Строка вывода: полученные байты без перевода строки либо замена.
    public enum Line: Sendable, Equatable {
        case text(Data)
        case omitted
    }

    /// Начало строки, для которой перевод строки ещё не получен.
    public private(set) var pending = Data()
    /// Текущая строка превысила предел: данные пропускаются до перевода строки.
    public private(set) var skipping = false

    public init() {}

    /// Данные очередной датаграммы; возвращает завершённые строки.
    public mutating func append(_ bytes: UnsafeRawBufferPointer) -> [Line] {
        var lines: [Line] = []
        var start = 0
        while start < bytes.count {
            let rest = UnsafeRawBufferPointer(rebasing: bytes[start...])
            guard let offset = rest.firstIndex(of: 0x0A) else {
                take(rest, into: &lines)
                break
            }
            take(UnsafeRawBufferPointer(rebasing: rest[..<offset]), into: &lines)
            if skipping {
                skipping = false
            } else {
                lines.append(.text(pending))
            }
            pending = Data()
            start += offset + 1
        }
        return lines
    }

    /// Часть строки без перевода строки: дописывается либо, сверх предела,
    /// заменяется одним сообщением и пропускается до перевода строки.
    private mutating func take(_ part: UnsafeRawBufferPointer, into lines: inout [Line]) {
        guard !skipping, !part.isEmpty else { return }
        guard pending.count + part.count <= Self.limit else {
            pending = Data()
            skipping = true
            lines.append(.omitted)
            return
        }
        pending.append(contentsOf: part)
    }

    public mutating func append(_ data: Data) -> [Line] {
        data.withUnsafeBytes { append($0) }
    }

    /// Вывод кончился: непустой остаток — запись.
    public mutating func finish() -> [Line] {
        defer {
            pending = Data()
            skipping = false
        }
        return skipping || pending.isEmpty ? [] : [.text(pending)]
    }
}
