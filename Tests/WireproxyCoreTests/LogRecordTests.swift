import Foundation
import Testing
import WireproxyCore

/// Запись лога и строка сегмента (FR-035, FR-054; data-model.md
/// `LogRecord.timestamp`, `LogRecord.source`, `LogRecord.text`;
/// contracts/storage.md, «Сегмент лога»).
@Suite struct LogRecordTests {
    static let moment = Date(timeIntervalSince1970: 1_796_299_588.512)

    /// Время хранится с точностью до миллисекунды: сравнивается в этих пределах.
    static func same(_ stored: StoredLogRecord?, _ source: LogSource, _ text: Data) -> Bool {
        guard let stored else { return false }
        return abs(stored.timestamp.timeIntervalSince(moment)) < 0.0005 && stored.source == source && stored.text == text
    }

    static func record(_ text: Data, _ source: LogSource = .wireproxy) -> LogRecord {
        LogRecord(timestamp: moment, source: source, text: text)
    }

    @Test func theSegmentLineHasTimeSourceAndText() throws {
        let line = Self.record(Data("peer(AbCd…WxYz) - Sending handshake initiation".utf8)).encodedLine()
        #expect(line.last == 0x0A)
        let object = try #require(try JSONSerialization.jsonObject(with: line.dropLast()) as? [String: String])
        #expect(object == ["t": "2026-12-03T12:06:28.512Z", "s": "wireproxy", "m": "peer(AbCd…WxYz) - Sending handshake initiation"])
    }

    @Test func aRecordIsReadBackUnchanged() throws {
        let text = Data("quote \" backslash \\ tab \t newline-free \u{1} end".utf8)
        let stored = try #require(LogRecord.decode(Self.record(text, .manager).encodedLine().dropLast()))
        #expect(Self.same(stored, .manager, text))
    }

    @Test func aLineThatIsNotUTF8IsStoredWithoutChangingItsBytes() throws {
        let bytes = Data([0x66, 0xFF, 0xFE, 0x00, 0x80, 0x67])
        let line = Self.record(bytes).encodedLine()
        let object = try #require(try JSONSerialization.jsonObject(with: line.dropLast()) as? [String: String])
        #expect(object["m"] == nil)
        #expect(object["x"] == bytes.base64EncodedString())
        #expect(LogRecord.decode(line.dropLast())?.text == bytes)
    }

    @Test(arguments: [LogSource.wireproxy, .manager])
    func aRecordOfExactlyTheLimitIsKept(source: LogSource) {
        let overhead = Self.record(Data(), source).encodedLine().count
        let text = Data(repeating: 0x61, count: LogRecord.limit - overhead)
        let line = Self.record(text, source).encodedLine()
        #expect(line.count == LogRecord.limit)
        #expect(LogRecord.decode(line.dropLast())?.text == text)
    }

    @Test(arguments: [LogSource.wireproxy, .manager])
    func aLargerRecordIsReplacedKeepingItsSource(source: LogSource) {
        let overhead = Self.record(Data(), source).encodedLine().count
        // Размер считается после кодирования: кавычка занимает два байта.
        let text = Data(repeating: 0x22, count: (LogRecord.limit - overhead) / 2 + 1)
        let line = Self.record(text, source).encodedLine()
        let stored = LogRecord.decode(line.dropLast())
        #expect(Self.same(stored, source, Data(LineAssembler.omittedText.utf8)))
        #expect(line.count <= LogRecord.limit)
    }

    @Test func aDamagedLineIsNotARecord() {
        for line in ["", "{", #"{"t":"x","s":"wireproxy","m":"a"}"#, #"{"t":"2026-12-03T12:06:28.512Z","s":"other","m":"a"}"#,
            #"{"t":"2026-12-03T12:06:28.512Z","s":"wireproxy"}"#]
        {
            #expect(LogRecord.decode(Data(line.utf8)) == nil, "\(line)")
        }
    }
}
