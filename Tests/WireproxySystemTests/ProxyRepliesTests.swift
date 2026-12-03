import Foundation
import Testing
import WireproxySystem

/// Разбор ответов прокси и цели (R-12): ответ SOCKS5 на запрос соединения и
/// начало ответа HTTP/1.x. Разбор не хранит состояния, поэтому тесты
/// перебирают все точки, в которых ответ может прерваться.
@Suite struct ProxyRepliesTests {
    static let ipv4: [UInt8] = [5, 0, 0, 1, 127, 0, 0, 1, 0x1F, 0x90]
    static let ipv6: [UInt8] = [5, 0, 0, 4] + [UInt8](repeating: 0, count: 15) + [1, 0x1F, 0x90]
    static let domain: [UInt8] = [5, 0, 0, 3, 9] + Array("localhost".utf8) + [0x1F, 0x90]
    static let longestDomain: [UInt8] = [5, 0, 0, 3, 255] + [UInt8](repeating: 0x61, count: 255) + [0, 80]

    static func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

    // MARK: - SOCKS5

    @Test(arguments: [ipv4, ipv6, domain, longestDomain])
    func wholeSocksReplyIsAcceptedAndNothingMoreIsConsumed(reply: [UInt8]) {
        #expect(SocksReply.parse(reply) == .accepted(consumed: reply.count))
        // Байты после ответа — уже данные туннеля.
        #expect(SocksReply.parse(reply + [0x16, 0x03, 0x01]) == .accepted(consumed: reply.count))
        #expect(reply.count <= SocksReply.maximumLength)
    }

    @Test(arguments: [ipv4, ipv6, domain, longestDomain])
    func everyBeginningOfASocksReplyAsksForMoreBytes(reply: [UInt8]) {
        for count in 0..<reply.count {
            let part = Array(reply[..<count])
            guard case .incomplete(let needed) = SocksReply.parse(part) else {
                Issue.record("first \(count) bytes are not incomplete: \(SocksReply.parse(part))")
                continue
            }
            // Нужно больше, чем уже есть, и не больше, чем весь ответ.
            #expect(needed > count && needed <= reply.count, "first \(count) bytes: needed \(needed)")
        }
    }

    static let refusedSocksReplies: [[UInt8]] = [
        // Другая версия протокола.
        [4, 0, 0, 1, 127, 0, 0, 1, 0, 80],
        // Прокси сообщает об отказе.
        [5, 1, 0, 1, 0, 0, 0, 0, 0, 0],
        [5, 5, 0, 1, 0, 0, 0, 0, 0, 0],
        // Зарезервированный байт не нулевой.
        [5, 0, 1, 1, 127, 0, 0, 1, 0, 80],
        [5, 0, 0xFF, 1, 127, 0, 0, 1, 0, 80],
        // Неизвестный вид адреса.
        [5, 0, 0, 0, 127, 0, 0, 1, 0, 80],
        [5, 0, 0, 2, 127, 0, 0, 1, 0, 80],
        [5, 0, 0, 5, 127, 0, 0, 1, 0, 80],
        // Доменное имя нулевой длины.
        [5, 0, 0, 3, 0, 0, 80],
    ]

    @Test(arguments: refusedSocksReplies)
    func malformedOrRefusingSocksReplyIsRejected(reply: [UInt8]) {
        #expect(SocksReply.parse(reply) == .rejected)
        // Отказ виден, как только пришёл байт, который его определяет: остаток ждать незачем.
        let decisive = reply.indices.first { SocksReply.parse(Array(reply[...$0])) == .rejected }
        #expect(decisive != nil && (decisive ?? 0) <= 4)
        for count in 0..<(decisive ?? 0) {
            if case .incomplete = SocksReply.parse(Array(reply[..<count])) { continue }
            Issue.record("first \(count) bytes: \(SocksReply.parse(Array(reply[..<count])))")
        }
    }

    // MARK: - Строка состояния HTTP

    static let statusLines: [(String, Int?)] = [
        ("HTTP/1.1 200 OK", 200), ("HTTP/1.0 200 OK", 200), ("HTTP/1.1 204", 204), ("HTTP/1.1 204 ", 204),
        ("HTTP/1.1 100 Continue", 100), ("HTTP/1.1 599 Custom", 599), ("HTTP/1.1 407 Proxy Authentication Required", 407),
        ("HTTP/1.1 099 Low", nil), ("HTTP/1.1 600 High", nil), ("HTTP/1.1 2000 OK", nil), ("HTTP/1.1 200OK", nil),
        ("HTTP/1.1 20", nil), ("HTTP/1.1 +20 OK", nil), ("HTTP/1.1 0204 OK", nil), ("HTTP/1.1  204 OK", nil),
        ("HTTP/1.1\t204 OK", nil), ("HTTP/1.Z 200 OK", nil), ("HTTP/2 200 OK", nil), ("HTTP/2.0 200 OK", nil),
        ("HTTP/9.9 204 OK", nil), ("http/1.1 200 OK", nil), (" HTTP/1.1 200 OK", nil), ("ICY 200 OK", nil), ("", nil),
        ("HTTP/1.1 2x0 OK", nil), ("HTTP/1.1 ２０４ OK", nil),
        // Пояснение к коду: табуляция, пробел, печатные знаки и байты старше 0x7F (RFC 9112, раздел 4).
        ("HTTP/1.1 204 No\tContent", 204), ("HTTP/1.1 200 Соединение установлено", 200), ("HTTP/1.1 204  ~!@#", 204),
        // Управляющие байты в пояснении — это не строка состояния.
        ("HTTP/1.1 204 \u{0}", nil), ("HTTP/1.1 204 OK\u{0}", nil), ("HTTP/1.1 204 No\u{1}Content", nil),
        ("HTTP/1.1 204 OK\nX-Bare: 1", nil), ("HTTP/1.1 204 OK\rX-Bare: 1", nil), ("HTTP/1.1 204 \u{1B}[0m", nil),
        ("HTTP/1.1 204 OK\u{7F}", nil), ("HTTP/1.1 204 \u{8}", nil), ("HTTP/1.1 204 \u{1F}", nil),
    ]

    @Test(arguments: statusLines)
    func statusLineIsReadStrictly(line: String, status: Int?) {
        #expect(HTTPResponseHead.status(ofLine: Self.bytes(line)) == status, "\(line)")
    }

    // MARK: - Строка заголовка HTTP

    static let fieldLines: [(String, Bool)] = [
        ("Via: 1.1 fake", true), ("Link: </a>; rel=preload", true), ("X-Empty:", true), ("X-Empty: ", true),
        ("X-Tab:\tvalue\twith\ttabs\t", true), ("X-No-Space:value", true), ("Proxy-Agent: fake/1.0 (x; y) \"q\"", true),
        ("a: b", true), ("X.Y_z-1!#$%&'*+^`|~: v", true), ("X-Text: значение ü", true), ("X-Colons: a:b:c", true),
        // Нет двоеточия.
        ("NoColon", false), ("HTTP/1.1 200 OK", false), ("HTTP/1.1 204 No Content", false), ("", false),
        // Имя поля — не слово: пусто, с пробелом, с пробелом перед двоеточием, с разделителем.
        (": value", false), ("Bad Header: x", false), ("X-A : x", false), ("X-A\t: x", false), ("X/A: x", false),
        ("X(A): x", false), ("X\"A: x", false), ("Имя: x", false), ("HTTP/1.1 200 OK: x", false),
        // Устаревший перенос строки заголовка: строка начинается с пробела либо табуляции.
        (" folded", false), ("\tfolded", false), (" X-A: x", false),
        // Управляющие байты в значении и в имени.
        ("X-A: a\u{0}b", false), ("X-A: a\nX-B: b", false), ("X-A: a\rb", false), ("X-A: a\u{7F}", false),
        ("X-A: \u{1B}[0m", false), ("X\u{0}A: x", false), ("X-A: a\u{B}b", false),
    ]

    @Test(arguments: fieldLines)
    func fieldLineIsReadStrictly(line: String, isValid: Bool) {
        #expect(HTTPResponseHead.isFieldLine(Self.bytes(line)) == isValid, "\(line.debugDescription)")
    }

    static let goodHeaders = "Via: 1.1 fake\r\nX-Empty:\r\nX-Tab:\tv\t\r\nX.Y_z-1!#$%&'*+^`|~: значение ü\r\n"

    @Test(arguments: ["HTTP/1.1 200 OK", "HTTP/1.1 100 Continue"])
    func blockOfWellFormedHeadersIsReadInAnyParts(statusLine: String) {
        // Каждое начало блока — «байт недостаточно»; блок целиком принят.
        let head = Self.bytes(statusLine + "\r\n" + Self.goodHeaders + "\r\n")
        for count in 0..<head.count {
            #expect(HTTPResponseHead.parse(Array(head[..<count]), wholeHead: true) == .incomplete, "first \(count) bytes")
        }
        let parsed = HTTPResponseHead.parse(head + Self.bytes("HTTP/1.1 204 No Content\r\n\r\n"), wholeHead: true)
        #expect(parsed == (statusLine.contains("100") ? .interim(consumed: head.count) : .final(status: 200, consumed: head.count)))
    }

    @Test(arguments: ["HTTP/1.1 200 OK", "HTTP/1.1 100 Continue", "HTTP/1.1 103 Early Hints"])
    func malformedHeaderLineMakesTheBlockMalformed(statusLine: String) {
        for line in Self.fieldLines where !line.1 && !line.0.isEmpty {
            let head = Self.bytes(statusLine + "\r\nVia: 1.1 fake\r\n" + line.0 + "\r\nX-After: 1\r\n\r\n")
            #expect(HTTPResponseHead.parse(head, wholeHead: true) == .malformed, "\(line.0.debugDescription)")
            // Отказ виден, как только пришла сама строка: остаток блока ждать незачем.
            let upToLine = Self.bytes(statusLine + "\r\nVia: 1.1 fake\r\n" + line.0 + "\r\n")
            #expect(HTTPResponseHead.parse(upToLine, wholeHead: true) == .malformed, "\(line.0.debugDescription) without the rest")
        }
    }

    @Test(arguments: [true, false])
    func nextStatusLineIsNotSwallowedAsAHeaderOfAnInterimAnswer(wholeHead: Bool) {
        // Пустой строки после промежуточного ответа нет: следующая строка состояния — не его заголовок.
        let glued = Self.bytes("HTTP/1.1 100 Continue\r\nHTTP/1.1 204 No Content\r\n\r\n")
        #expect(HTTPResponseHead.parse(glued, wholeHead: wholeHead) == .malformed)
        let withHeader = Self.bytes("HTTP/1.1 103 Early Hints\r\nLink: </a>\r\nHTTP/1.1 200 OK\r\n\r\n")
        #expect(HTTPResponseHead.parse(withHeader, wholeHead: wholeHead) == .malformed)
    }

    @Test func headersOfTheFinalAnswerAreNotReadWhenTheHeadIsNotNeeded() {
        // Заголовки итогового ответа цели проба не читает: решает строка состояния.
        let line = Self.bytes("HTTP/1.1 204 No Content\r\n")
        let head = line + Self.bytes("Bad Header: x\r\n folded\r\n\r\n")
        #expect(HTTPResponseHead.parse(head, wholeHead: false) == .final(status: 204, consumed: line.count))
        #expect(HTTPResponseHead.parse(head, wholeHead: true) == .malformed)
    }

    // MARK: - Начало ответа HTTP

    @Test func finalAnswerWithItsHeadersIsReadWholeWhenTheHeadIsNeeded() {
        let head = Self.bytes("HTTP/1.1 200 Connection established\r\nVia: 1.1 fake\r\n\r\n")
        for count in 0..<head.count {
            #expect(HTTPResponseHead.parse(Array(head[..<count]), wholeHead: true) == .incomplete, "first \(count) bytes")
        }
        #expect(HTTPResponseHead.parse(head, wholeHead: true) == .final(status: 200, consumed: head.count))
        // Байты после пустой строки — уже данные туннеля.
        #expect(HTTPResponseHead.parse(head + [0x16, 0x03], wholeHead: true) == .final(status: 200, consumed: head.count))
        let bare = Self.bytes("HTTP/1.1 201\r\n\r\n")
        #expect(HTTPResponseHead.parse(bare, wholeHead: true) == .final(status: 201, consumed: bare.count))
    }

    @Test func finalAnswerIsKnownFromItsStatusLineWhenTheHeadIsNotNeeded() {
        let line = Self.bytes("HTTP/1.1 204 No Content\r\n")
        for count in 0..<line.count {
            #expect(HTTPResponseHead.parse(Array(line[..<count]), wholeHead: false) == .incomplete, "first \(count) bytes")
        }
        #expect(HTTPResponseHead.parse(line, wholeHead: false) == .final(status: 204, consumed: line.count))
        // Заголовки итогового ответа не ограничиваются: они не читаются.
        let long = line + [UInt8](repeating: 0x61, count: 20_000)
        #expect(HTTPResponseHead.parse(long, wholeHead: false) == .final(status: 204, consumed: line.count))
    }

    @Test(arguments: [100, 102, 103, 199], [true, false])
    func interimAnswerIsSkippedWithItsHeaders(status: Int, wholeHead: Bool) {
        let interim = Self.bytes("HTTP/1.1 \(status) Interim\r\nLink: </a>; rel=preload\r\n\r\n")
        let final = Self.bytes("HTTP/1.1 204 No Content\r\n\r\n")
        for count in 0..<interim.count {
            #expect(HTTPResponseHead.parse(Array(interim[..<count]), wholeHead: wholeHead) == .incomplete, "first \(count) bytes")
        }
        #expect(HTTPResponseHead.parse(interim, wholeHead: wholeHead) == .interim(consumed: interim.count))
        #expect(HTTPResponseHead.parse(interim + final, wholeHead: wholeHead) == .interim(consumed: interim.count))
    }

    @Test func switchingProtocolsIsAFinalAnswer() {
        // 101 — не промежуточный ответ: за ним идёт другой протокол.
        let head = Self.bytes("HTTP/1.1 101 Switching Protocols\r\nUpgrade: x\r\n\r\n")
        #expect(HTTPResponseHead.parse(head, wholeHead: true) == .final(status: 101, consumed: head.count))
        #expect(HTTPResponseHead.parse(head, wholeHead: false) == .final(status: 101, consumed: Self.bytes("HTTP/1.1 101 Switching Protocols\r\n").count))
    }

    @Test func severalInterimAnswersLeadToTheFinalOne() {
        var rest = Self.bytes("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 102 Processing\r\n\r\nHTTP/1.1 103 Early Hints\r\nLink: </a>\r\n\r\nHTTP/1.1 204 No Content\r\n\r\n")
        var skipped = 0
        while case .interim(let consumed) = HTTPResponseHead.parse(rest, wholeHead: false) {
            rest.removeFirst(consumed)
            skipped += 1
        }
        #expect(skipped == 3)
        #expect(HTTPResponseHead.parse(rest, wholeHead: false) == .final(status: 204, consumed: Self.bytes("HTTP/1.1 204 No Content\r\n").count))
    }

    @Test(arguments: [true, false])
    func malformedStatusLineIsNotAnAnswer(wholeHead: Bool) {
        for line in Self.statusLines where line.1 == nil {
            #expect(HTTPResponseHead.parse(Self.bytes(line.0 + "\r\n\r\n"), wholeHead: wholeHead) == .malformed, "\(line.0)")
        }
    }

    @Test(arguments: [true, false])
    func statusLineIsLimitedInLength(wholeHead: Bool) {
        let limit = HTTPResponseHead.statusLineLimit
        let prefix = "HTTP/1.1 204 "
        let longest = Self.bytes(prefix + String(repeating: "a", count: limit - prefix.utf8.count))
        #expect(longest.count == limit)
        // Строка ровно в предел принимается; длиннее на байт — нет.
        #expect(HTTPResponseHead.parse(longest + Self.bytes("\r\n\r\n"), wholeHead: wholeHead) == .final(status: 204, consumed: wholeHead ? limit + 4 : limit + 2))
        #expect(HTTPResponseHead.parse(longest + Self.bytes("a\r\n\r\n"), wholeHead: wholeHead) == .malformed)
        // Конца строки нет: пока строка может уложиться в предел, нужны ещё байты.
        #expect(HTTPResponseHead.parse(longest, wholeHead: wholeHead) == .incomplete)
        #expect(HTTPResponseHead.parse(longest + [0x0D], wholeHead: wholeHead) == .incomplete)
        #expect(HTTPResponseHead.parse(longest + Self.bytes("aa"), wholeHead: wholeHead) == .malformed)
        #expect(HTTPResponseHead.parse([UInt8](repeating: 0x61, count: 5000), wholeHead: wholeHead) == .malformed)
    }

    @Test(arguments: [("HTTP/1.1 200 OK", true), ("HTTP/1.1 100 Continue", true), ("HTTP/1.1 100 Continue", false)])
    func blockOfHeadersIsLimitedInLength(statusLine: String, wholeHead: Bool) {
        let limit = HTTPResponseHead.headLimit
        let start = statusLine + "\r\nX-Fill: "
        let exact = Self.bytes(start + String(repeating: "a", count: limit - start.utf8.count - 4) + "\r\n\r\n")
        #expect(exact.count == limit)
        // Блок ровно в предел принимается; длиннее на байт — нет.
        if case .malformed = HTTPResponseHead.parse(exact, wholeHead: wholeHead) { Issue.record("a block of \(limit) bytes is refused") }
        if case .incomplete = HTTPResponseHead.parse(exact, wholeHead: wholeHead) { Issue.record("a block of \(limit) bytes is incomplete") }
        let over = Self.bytes(start + String(repeating: "a", count: limit - start.utf8.count - 3) + "\r\n\r\n")
        #expect(HTTPResponseHead.parse(over, wholeHead: wholeHead) == .malformed)
        // Конца блока нет: до предела — ждать, на пределе — отказ.
        #expect(HTTPResponseHead.parse(Array(exact[..<(limit - 1)]), wholeHead: wholeHead) == .incomplete)
        #expect(HTTPResponseHead.parse(Array(over[..<limit]), wholeHead: wholeHead) == .malformed)
    }
}
