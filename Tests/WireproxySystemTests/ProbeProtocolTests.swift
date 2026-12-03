import Foundation
import ProbeStubs
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Разбор ответов прокси и цели пробой соединения (R-12; FR-022, FR-024,
/// FR-044, FR-050): ответ, пришедший частями, допустимые и недопустимые
/// формы ответа SOCKS5 (RFC 1928) и HTTP (RFC 9110, RFC 9112), адрес
/// проверки, который не может быть частью запроса. Заглушка прокси отдаёт
/// заданный ответ на запрос соединения с целью, заглушка цели — заданные
/// байты вместо обычного ответа; обе слушают только на loopback.
@Suite struct ProbeProtocolTests {
    /// Поля управления заглушкой прокси: заданный ответ частями.
    static func reply(_ parts: [String], closes: Bool = false) -> [String] {
        let list = parts.map { part -> String in
            let encoded = (try? JSONEncoder().encode(part)).map { String(decoding: $0, as: UTF8.self) }
            return encoded ?? "\"\""
        }
        return [#""replyParts": [\#(list.joined(separator: ", "))]"#] + (closes ? [#""closeAfterReply": true"#] : [])
    }

    /// Байты ответа SOCKS5 шестнадцатеричной записью.
    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static let ipv4Reply: [UInt8] = [5, 0, 0, 1, 127, 0, 0, 1, 0x1F, 0x90]
    static let ipv6Reply: [UInt8] = [5, 0, 0, 4] + [UInt8](repeating: 0, count: 15) + [1, 0x1F, 0x90]
    static let domainReply: [UInt8] = [5, 0, 0, 3, 9] + Array("localhost".utf8) + [0x1F, 0x90]

    /// Ответ, разбитый на две части после `count` байт.
    static func split(_ bytes: [UInt8], after count: Int) -> [String] {
        [hex(Array(bytes[..<count])), hex(Array(bytes[count...]))]
    }

    // MARK: - SOCKS5: ответ на запрос соединения

    static let splitSocksReplies: [[String]] = [
        split(ipv4Reply, after: 4), split(ipv4Reply, after: 6), split(ipv6Reply, after: 4), split(ipv6Reply, after: 12),
        split(domainReply, after: 4), split(domainReply, after: 5), split(domainReply, after: 9),
    ]

    @Test(arguments: splitSocksReplies)
    func socksReplyThatArrivesInTwoPartsOpensTheTunnel(parts: [String]) async throws {
        // Заголовок ответа и адрес приходят разными чтениями: ответ тот же.
        let server = try ProbeMatrixTests.trustedServer()
        let seen = try await ProbeMatrixTests.observe(.socks5, server: server, proxyFields: Self.reply(parts))

        #expect(seen.outcome == .success, "\(seen.outcome) after \(seen.elapsed)")
        #expect(seen.targetWasReachedOnlyThroughTheProxy)
    }

    @Test(arguments: [ipv4Reply, ipv6Reply, domainReply])
    func socksReplyWithAnyKindOfBoundAddressOpensTheTunnel(bytes: [UInt8]) async throws {
        // Адрес в ответе — IPv4, IPv6 либо доменное имя (RFC 1928, раздел 6).
        let server = try ProbeMatrixTests.trustedServer()
        let seen = try await ProbeMatrixTests.observe(.socks5, server: server, proxyFields: Self.reply([Self.hex(bytes)]))

        #expect(seen.outcome == .success, "\(seen.outcome) after \(seen.elapsed)")
        #expect(seen.targetWasReachedOnlyThroughTheProxy)
    }

    static let refusedSocksReplies: [[UInt8]] = [
        // Зарезервированный байт не нулевой.
        [5, 0, 1, 1, 127, 0, 0, 1, 0x1F, 0x90],
        // Доменное имя нулевой длины.
        [5, 0, 0, 3, 0, 0x1F, 0x90],
        // Неизвестный вид адреса.
        [5, 0, 0, 2, 127, 0, 0, 1, 0x1F, 0x90],
        // Другая версия протокола.
        [4, 0, 0, 1, 127, 0, 0, 1, 0x1F, 0x90],
        // Прокси сообщает об отказе.
        [5, 2, 0, 1, 0, 0, 0, 0, 0, 0],
    ]

    @Test(arguments: refusedSocksReplies)
    func malformedOrRefusingSocksReplyIsAConnectionFailure(bytes: [UInt8]) async throws {
        // Заглушка прокси соединена с целью и готова пересылать: успех был бы виден.
        let server = try ProbeMatrixTests.trustedServer()
        let seen = try await ProbeMatrixTests.observe(.socks5, server: server, proxyFields: Self.reply([Self.hex(bytes)]))

        #expect(ProbeMatrixTests.isFailure(seen.outcome, .connectionFailed))
        #expect(seen.elapsed < .seconds(3), "elapsed \(seen.elapsed)")
        #expect(seen.targetRequests.isEmpty)
    }

    static let cutSocksReplies: [[UInt8]] = [Array(ipv4Reply[..<3]), Array(ipv4Reply[..<6]), Array(domainReply[..<8])]

    @Test(arguments: cutSocksReplies)
    func socksReplyCutShortIsAConnectionFailure(bytes: [UInt8]) async throws {
        // Прокси закрыл соединение посреди ответа: проверка не ждёт срока.
        let server = try ProbeMatrixTests.trustedServer()
        let seen = try await ProbeMatrixTests.observe(
            .socks5, server: server, proxyFields: Self.reply([Self.hex(bytes)], closes: true))

        #expect(ProbeMatrixTests.isFailure(seen.outcome, .connectionFailed))
        #expect(seen.elapsed < .seconds(3), "elapsed \(seen.elapsed)")
        #expect(seen.targetConnectionPorts.isEmpty)
    }

    // MARK: - HTTP: ответ прокси на CONNECT

    static let acceptedConnectReplies: [[String]] = [
        ["HTTP/1.1 200 Connection established\r\n\r\n"],
        ["HTTP/1.0 200 OK\r\n\r\n"],
        ["HTTP/1.1 201 Created\r\n\r\n"],
        ["HTTP/1.1 204 No Content\r\nVia: 1.1 fake\r\n\r\n"],
        ["HTTP/1.1 299\r\n\r\n"],
        // Ответ частями: строка состояния и заголовки приходят разными чтениями.
        ["HTTP/1.1 2", "00 Connection established\r\n", "Via: 1.1 fake\r\n", "\r\n"],
        // Промежуточные ответы перед итоговым.
        ["HTTP/1.1 100 Continue\r\n\r\n", "HTTP/1.1 103 Early Hints\r\nLink: </a>; rel=preload\r\n\r\nHTTP/1.1 200 OK\r\n\r\n"],
        // Заголовки допустимого вида: пустое значение, табуляция, знаки слова в имени, байты старше 0x7F.
        ["HTTP/1.1 200 OK\r\nX-Empty:\r\nX-Tab:\tv\t\r\nX.Y_z-1!#$%&'*+^`|~: значение ü\r\nProxy-Agent: fake/1.0 (x; y)\r\n\r\n"],
        ["HTTP/1.1 100 Continue\r\nX-Empty:\r\nX-No-Space:v\r\n", "\r\nHTTP/1.1 200 OK\r\nVia: 1.1 fake\r", "\n\r\n"],
    ]

    @Test(arguments: acceptedConnectReplies)
    func anySuccessfulAnswerToConnectOpensTheTunnel(parts: [String]) async throws {
        // Туннель устанавливает любой ответ 2xx (RFC 9110, раздел 9.3.6).
        let server = try ProbeMatrixTests.trustedServer()
        let seen = try await ProbeMatrixTests.observe(.http, server: server, proxyFields: Self.reply(parts))

        #expect(seen.outcome == .success, "\(seen.outcome) after \(seen.elapsed)")
        #expect(seen.targetWasReachedOnlyThroughTheProxy)
    }

    static let refusedConnectReplies: [String] = [
        "HTTP/1.1 2000 OK\r\n\r\n",
        "HTTP/1.1 200OK\r\n\r\n",
        "HTTP/1.Z 200 OK\r\n\r\n",
        "HTTP/2 200 OK\r\n\r\n",
        "HTTP/1.1  200 OK\r\n\r\n",
        "HTTP/1.1 +20 OK\r\n\r\n",
        "HTTP/1.1 099 Low\r\n\r\n",
        "HTTP/1.1 600 High\r\n\r\n",
        "HTTP/1.1 101 Switching Protocols\r\n\r\n",
        "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1/\r\n\r\n",
        "HTTP/1.1 502 Bad Gateway\r\n\r\n",
        // Строка заголовка — не «имя: значение».
        "HTTP/1.1 200 OK\r\nNoColon\r\n\r\n",
        "HTTP/1.1 200 OK\r\n: empty-name\r\n\r\n",
        "HTTP/1.1 200 OK\r\nBad Header: x\r\n\r\n",
        "HTTP/1.1 200 OK\r\nX-A : x\r\n\r\n",
        "HTTP/1.1 200 OK\r\nVia: 1.1 fake\r\nX/A: x\r\n\r\n",
        // Управляющие байты в значении, одиночный LF.
        "HTTP/1.1 200 OK\r\nX-A: a\u{0}b\r\n\r\n",
        "HTTP/1.1 200 OK\r\nX-A: a\u{7F}\r\n\r\n",
        "HTTP/1.1 200 OK\r\nX-A: a\nX-B: b\r\n\r\n",
        // Устаревший перенос строки заголовка.
        "HTTP/1.1 200 OK\r\nX-A: a\r\n folded\r\n\r\n",
        "HTTP/1.1 200 OK\r\nX-A: a\r\n\tfolded\r\n\r\n",
        // То же в промежуточном ответе перед успешным итоговым.
        "HTTP/1.1 100 Continue\r\nBad Header: x\r\n\r\nHTTP/1.1 200 OK\r\n\r\n",
        "HTTP/1.1 103 Early Hints\r\nLink: </a>\r\n folded\r\n\r\nHTTP/1.1 200 OK\r\n\r\n",
        // Пустой строки после промежуточного ответа нет: строка состояния — не его заголовок.
        "HTTP/1.1 100 Continue\r\nHTTP/1.1 200 OK\r\n\r\n",
        "HTTP/1.1 103 Early Hints\r\nLink: </a>\r\nHTTP/1.1 200 OK\r\n\r\n",
        // Управляющие байты в строке состояния.
        "HTTP/1.1 200 \u{0}\r\n\r\n",
        "HTTP/1.1 200 OK\u{0}\r\n\r\n",
        "HTTP/1.1 200 OK\nX-Bare: 1\r\n\r\n",
        "HTTP/1.1 200 OK\rX-Bare: 1\r\n\r\n",
        // Строка состояния длиннее предела.
        "HTTP/1.1 200 " + String(repeating: "a", count: 1100) + "\r\n\r\n",
        // Заголовки длиннее предела.
        "HTTP/1.1 200 OK\r\nX-Fill: " + String(repeating: "a", count: 9000) + "\r\n\r\n",
        // Промежуточный ответ с заголовками длиннее предела.
        "HTTP/1.1 100 Continue\r\nX-Fill: " + String(repeating: "a", count: 9000) + "\r\n\r\nHTTP/1.1 200 OK\r\n\r\n",
    ]

    @Test(arguments: refusedConnectReplies)
    func malformedOrRefusingAnswerToConnectIsAConnectionFailure(reply: String) async throws {
        // Заглушка прокси соединена с целью и готова пересылать: успех был бы виден.
        let server = try ProbeMatrixTests.trustedServer()
        let seen = try await ProbeMatrixTests.observe(.http, server: server, proxyFields: Self.reply([reply]))

        #expect(ProbeMatrixTests.isFailure(seen.outcome, .connectionFailed), "\(reply.prefix(24))")
        #expect(seen.elapsed < .seconds(3), "elapsed \(seen.elapsed)")
        #expect(seen.targetRequests.isEmpty)
    }

    @Test(arguments: ["HTTP/1.1 2", "HTTP/1.1 200 OK\r\n", "HTTP/1.1 100 Continue\r\n\r\n"])
    func answerToConnectCutShortIsAConnectionFailure(reply: String) async throws {
        let server = try ProbeMatrixTests.trustedServer()
        let seen = try await ProbeMatrixTests.observe(.http, server: server, proxyFields: Self.reply([reply], closes: true))

        #expect(ProbeMatrixTests.isFailure(seen.outcome, .connectionFailed))
        #expect(seen.elapsed < .seconds(3), "elapsed \(seen.elapsed)")
        #expect(seen.targetConnectionPorts.isEmpty)
    }

    // MARK: - HTTP: ответ цели

    static func target(_ parts: [String], closes: Bool = true) throws -> TargetServer {
        try ProbeMatrixTests.trustedServer(.raw(parts, closes: closes))
    }

    static let acceptedTargetAnswers: [[String]] = [
        ["HTTP/1.1 204 No Content\r\n\r\n"],
        ["HTTP/1.0 204 No Content\r\n\r\n"],
        ["HTTP/1.1 204\r\n\r\n"],
        // Строка состояния частями.
        ["HTTP/1.1 2", "04 No Content\r", "\n\r\n"],
        // Промежуточные ответы перед итоговым: одной частью и по частям.
        ["HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 103 Early Hints\r\nLink: </s>; rel=preload\r\n\r\nHTTP/1.1 204 No Content\r\n\r\n"],
        ["HTTP/1.1 100 Continue\r\n\r\n", "HTTP/1.1 103 Early Hints\r\nLink: </s>", "; rel=preload\r\n\r\n", "HTTP/1.1 204 No Content\r\n\r\n"],
        ["HTTP/1.1 102 Processing\r\n\r\n", "HTTP/1.1 102 Processing\r\n\r\n", "HTTP/1.1 102 Processing\r\n\r\n", "HTTP/1.1 204 No Content\r\n\r\n"],
        // Промежуточные ответы с заголовками допустимого вида.
        ["HTTP/1.1 103 Early Hints\r\nX-Empty:\r\nX-Tab:\tv\t\r\nX.Y_z-1!#$%&'*+^`|~: значение ü\r\n\r\nHTTP/1.1 204 No Content\r\n\r\n"],
        // Заголовки итогового ответа проба не читает: их вид на итог не влияет.
        ["HTTP/1.1 204 No Content\r\nBad Header: x\r\n folded\r\nNoColon\r\n\r\n"],
        // Заголовки итогового ответа пробе не нужны: их размер не ограничен.
        ["HTTP/1.1 204 No Content\r\nX-Fill: " + String(repeating: "a", count: 9000) + "\r\n\r\n"],
    ]

    @Test(arguments: acceptedTargetAnswers)
    func finalAnswerOfTheTargetDecidesTheCheck(parts: [String]) async throws {
        let server = try Self.target(parts)
        let seen = try await ProbeMatrixTests.observe(.http, server: server)

        #expect(seen.outcome == .success, "\(parts.first?.prefix(24) ?? "")")
        #expect(seen.targetWasReachedOnlyThroughTheProxy)
    }

    static let malformedTargetAnswers: [[String]] = [
        ["HTTP/1.1 +204 No Content\r\n\r\n"],
        ["HTTP/1.1 0204 No Content\r\n\r\n"],
        ["HTTP/1.1  204 No Content\r\n\r\n"],
        ["HTTP/1.1 204No Content\r\n\r\n"],
        ["HTTP/9.9 204 No Content\r\n\r\n"],
        ["HTTP/2 204 No Content\r\n\r\n"],
        ["http/1.1 204 No Content\r\n\r\n"],
        ["HTTP/1.1 20 Short\r\n\r\n"],
        ["HTTP/1.1 099 Low\r\n\r\n"],
        ["HTTP/1.1 600 High\r\n\r\n"],
        ["ICY 204 OK\r\n\r\n"],
        ["HTTP/1.1 101 Switching Protocols\r\nUpgrade: x\r\n\r\n"],
        // Строка заголовка промежуточного ответа — не «имя: значение».
        ["HTTP/1.1 100 Continue\r\nBad Header: x\r\n\r\nHTTP/1.1 204 No Content\r\n\r\n"],
        ["HTTP/1.1 100 Continue\r\nNoColon\r\n\r\nHTTP/1.1 204 No Content\r\n\r\n"],
        ["HTTP/1.1 100 Continue\r\nX-A : a\r\n\r\n", "HTTP/1.1 204 No Content\r\n\r\n"],
        ["HTTP/1.1 100 Continue\r\nX-A: a\u{0}\r\n\r\nHTTP/1.1 204 No Content\r\n\r\n"],
        ["HTTP/1.1 103 Early Hints\r\nLink: </a>\r\n", " folded\r\n\r\nHTTP/1.1 204 No Content\r\n\r\n"],
        // Пустой строки после промежуточного ответа нет: строка состояния — не его заголовок.
        ["HTTP/1.1 100 Continue\r\nHTTP/1.1 204 No Content\r\n\r\n"],
        ["HTTP/1.1 103 Early Hints\r\nLink: </a>\r\n", "HTTP/1.1 204 No Content\r\n\r\n"],
        // Управляющие байты в строке состояния.
        ["HTTP/1.1 204 \u{0}\r\n\r\n"],
        ["HTTP/1.1 204 No Content\u{0}\r\n\r\n"],
        ["HTTP/1.1 204 No Content\nX-Bare: 1\r\n\r\n"],
        ["HTTP/1.1 204 No Content\rX-Bare: 1\r\n\r\n"],
        ["HTTP/1.1 204 \u{7F}\r\n\r\n"],
        // Строка состояния длиннее предела: конец строки приходит второй частью.
        ["HTTP/1.1 204 " + String(repeating: "a", count: 1000), String(repeating: "a", count: 500) + "\r\n\r\n"],
        // Промежуточный ответ с заголовками длиннее предела.
        ["HTTP/1.1 100 Continue\r\nX-Fill: " + String(repeating: "a", count: 9000) + "\r\n\r\n", "HTTP/1.1 204 No Content\r\n\r\n"],
    ]

    @Test(arguments: malformedTargetAnswers)
    func malformedAnswerOfTheTargetIsAnUnexpectedResponse(parts: [String]) async throws {
        let server = try Self.target(parts)
        // И для адреса по умолчанию, и для адреса пользователя: это не ответ с кодом успеха.
        for expected in [ExpectedResponse.noContent, .anySuccess] {
            let seen = try await ProbeMatrixTests.observe(.http, server: server, expecting: expected)
            #expect(ProbeMatrixTests.isFailure(seen.outcome, .unexpectedResponse), "\(parts[0].prefix(24)) \(expected)")
        }
    }

    @Test func interimAnswersWithoutAFinalOneEndAtTheTimeLimit() async throws {
        // Одни промежуточные ответы — не результат: проверка идёт до своего срока.
        let server = try Self.target(["HTTP/1.1 100 Continue\r\n\r\n", "HTTP/1.1 103 Early Hints\r\n\r\n"], closes: false)
        let seen = try await ProbeMatrixTests.observe(.http, server: server, timeLimit: 1)

        #expect(ProbeMatrixTests.isFailure(seen.outcome, .timedOut))
        #expect(seen.elapsed >= .seconds(1) && seen.elapsed < .milliseconds(2500), "elapsed \(seen.elapsed)")
    }

    @Test func interimAnswersFollowedByTheEndOfTheConnectionAreAConnectionFailure() async throws {
        let server = try Self.target(["HTTP/1.1 100 Continue\r\n\r\n"])
        let seen = try await ProbeMatrixTests.observe(.http, server: server)

        #expect(ProbeMatrixTests.isFailure(seen.outcome, .connectionFailed))
    }

    // MARK: - Адрес проверки в запросах

    static let unacceptableAddresses: [String] = [
        "https://localhost%0d%0a%0d%0aGET%20/evil/",
        "https://local%20host/",
        "https://local%09host/",
        "https://localhost%0d%0aX-Injected:1/",
        "https://" + String(repeating: "a", count: 300) + "/",
        "https://[::1%25lo0]/",
    ]

    @Test(arguments: unacceptableAddresses, [ProxyKind.http, .socks5])
    func hostThatCannotBePartOfARequestFailsBeforeAnyConnection(address: String, kind: ProxyKind) async throws {
        // Узел после раскодирования содержит пробел, управляющие символы либо
        // слишком длинен: ни одного соединения с прокси, ни одного запроса.
        guard let url = URL(string: address) else { return }
        let server = try ProbeMatrixTests.trustedServer()
        let seen = try await ProbeMatrixTests.observe(kind, server: server, checkURL: url, settlingJournal: true)

        #expect(ProbeMatrixTests.isFailure(seen.outcome, .connectionFailed))
        #expect(seen.proxyConnectionCount == 0)
        #expect(seen.targetConnectionPorts.isEmpty)
    }

    @Test func encodedCharactersOfTheAddressAndTheCredentialsStayOutOfTheRequestLines() async throws {
        // Раскодированные данные пользователя не добавляют в запросы ни строк, ни заголовков.
        let server = try ProbeMatrixTests.trustedServer()
        let url = try #require(URL(string: "https://localhost:\(server.port)/a%0d%0aX-Path:%201?q=%0d%0aX-Query:%201"))
        let credentials = ProxyCredentials(username: "user\r\nX-User: 1", password: "pass\r\nX-Password: 1")
        let seen = try await ProbeMatrixTests.observe(.http, presenting: credentials, server: server, checkURL: url)

        #expect(seen.outcome == .success, "\(seen.outcome) after \(seen.elapsed)")
        // Запрос прокси: строка CONNECT, `Host` и учётные данные одной строкой Base64.
        let head = try #require(seen.proxyConnections.first?.requestHead)
        let basic = Data("\(credentials.username):\(credentials.password)".utf8).base64EncodedString()
        #expect(
            head.components(separatedBy: "\r\n") == [
                "CONNECT localhost:\(server.port) HTTP/1.1", "Host: localhost:\(server.port)", "Proxy-Authorization: Basic \(basic)",
            ])
        // Запрос цели: путь и параметры остались закодированными, заголовков два.
        let request = try #require(server.requests.first)
        #expect(request.target == "/a%0d%0aX-Path:%201?q=%0d%0aX-Query:%201")
        #expect(request.headers.map(\.name) == ProbeRequestContentTests.requiredHeaders)
        #expect(request.headers.first?.value == "localhost:\(server.port)")
    }
}
