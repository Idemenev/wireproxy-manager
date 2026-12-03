import Foundation

/// Запись лога (data-model.md `LogRecord.timestamp`, `LogRecord.source`,
/// `LogRecord.text`; contracts/storage.md, «Сегмент лога»).
public struct LogRecord: Sendable, Equatable {
    /// Наибольший размер записи вместе со служебными полями и переводом строки (FR-035).
    public static let limit = 65_536

    public var timestamp: Date
    public var source: LogSource
    /// Для `wireproxy` — байты строки как получены; для `manager` — текст сообщения.
    public var text: Data

    public init(timestamp: Date, source: LogSource, text: Data) {
        self.timestamp = timestamp
        self.source = source
        self.text = text
    }

    /// Строка сегмента с переводом строки. Запись, которая вместе со служебными
    /// полями превышает предел, заменяется сообщением о размере с тем же источником.
    public func encodedLine() -> Data {
        let line = Self.encode(timestamp: timestamp, source: source, text: text)
        guard line.count > Self.limit else { return line }
        // Замена не содержит данных исходной записи (FR-035).
        return Self.encode(timestamp: timestamp, source: source, text: Data(LineAssembler.omittedText.utf8))
    }

    /// Время записи: ISO 8601, UTC, миллисекунды.
    static let timeFormat = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private static func encode(timestamp: Date, source: LogSource, text: Data) -> Data {
        var line = Data(#"{"t":""#.utf8)
        line.append(contentsOf: timestamp.formatted(timeFormat).utf8)
        line.append(contentsOf: #"","s":""#.utf8)
        line.append(contentsOf: source.rawValue.utf8)
        if String(data: text, encoding: .utf8) != nil {
            line.append(contentsOf: #"","m":""#.utf8)
            // Кавычка и обратная косая черта — два байта, управляющий знак — шесть.
            for byte in text {
                switch byte {
                case 0x22: line.append(contentsOf: [0x5C, 0x22])
                case 0x5C: line.append(contentsOf: [0x5C, 0x5C])
                case 0x00..<0x20: line.append(contentsOf: String(format: "\\u%04x", byte).utf8)
                default: line.append(byte)
                }
            }
        } else {
            // Не UTF-8: байты строки в base64, без изменения.
            line.append(contentsOf: #"","x":""#.utf8)
            line.append(contentsOf: text.base64EncodedString().utf8)
        }
        line.append(contentsOf: "\"}\n".utf8)
        return line
    }

    /// Запись из строки сегмента без перевода строки; `nil` — строка повреждена.
    public static func decode(_ line: Data) -> StoredLogRecord? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
            let time = object["t"] as? String, let timestamp = try? timeFormat.parse(time),
            let source = (object["s"] as? String).flatMap(LogSource.init(rawValue:))
        else { return nil }
        if let text = object["m"] as? String { return StoredLogRecord(timestamp: timestamp, source: source, text: Data(text.utf8)) }
        if let encoded = object["x"] as? String, let bytes = Data(base64Encoded: encoded) {
            return StoredLogRecord(timestamp: timestamp, source: source, text: bytes)
        }
        return nil
    }
}
