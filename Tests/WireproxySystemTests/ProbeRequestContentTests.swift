import Foundation
import ProbeStubs
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Содержимое проверочного запроса (R-19, FR-039, FR-072): `GET` по адресу
/// проверки, без тела, без cookie, без заголовков и параметров, добавленных
/// приложением.
@Suite struct ProbeRequestContentTests {
    /// Заголовки запроса: только те, без которых запрос HTTP/1.1 не обходится.
    static let requiredHeaders = ["host", "connection"]

    @Test(arguments: [ProxyKind.http, .socks5])
    func requestIsABareGetOfTheCheckAddress(kind: ProxyKind) async throws {
        let server = try ProbeMatrixTests.trustedServer()
        // Прокси требует имя и пароль: до цели они дойти не должны.
        let first = try await ProbeMatrixTests.observe(
            kind, proxy: .requiresCredentials, presenting: ProbeMatrixTests.credentials, server: server)
        let second = try await ProbeMatrixTests.observe(
            kind, proxy: .requiresCredentials, presenting: ProbeMatrixTests.credentials, server: server)
        #expect(first.outcome == .success && second.outcome == .success)

        let requests = server.requests
        try #require(requests.count == 2)
        for request in requests {
            #expect(request.method == "GET")
            // Путь и параметры — ровно из адреса проверки.
            #expect(request.target == "/generate_204?probe=1")
            #expect(request.bodyBytes == 0)
            #expect(request.headers.map(\.name) == Self.requiredHeaders)
            #expect(request.headers.first?.value == "localhost:\(server.port)")
            // Учётные данные прокси в запрос к цели не попали.
            let text = request.headers.map(\.value).joined(separator: "\n")
            #expect(!text.contains(ProbeMatrixTests.credentials.password) && !text.contains(ProbeMatrixTests.credentials.username))
        }
        // Запросы одинаковы: от проверки к проверке ничего не накапливается и не меняется.
        #expect(requests[0] == requests[1])
    }

    @Test(arguments: [ProxyKind.http, .socks5])
    func hostHeaderNamesAnIPv6TargetInBrackets(kind: ProxyKind) async throws {
        // Узел IPv6 в заголовке `Host` — в квадратных скобках, как в адресе проверки.
        let server = try ProbeMatrixTests.trustedServer()
        let seen = try await ProbeMatrixTests.observe(kind, target: .ipv6, server: server)

        #expect(seen.outcome == .success)
        #expect(server.requests.first?.headers.first?.value == "[::1]:\(server.port)")
    }
}
