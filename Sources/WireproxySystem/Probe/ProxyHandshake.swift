import Foundation
import Network

/// Рукопожатие с прокси в единственном соединении пробы (R-12): HTTP CONNECT
/// либо SOCKS5 с именем и паролем. Работает под TLS: пока туннель не готов,
/// TLS не начинается, а после готовности байты идут сквозь обработчик без
/// изменений. Имя узла цели уходит прокси как есть: приложение его не
/// разрешает (FR-049).
final class ProxyHandshake: NWProtocolFramerImplementation {
    static let label = "wireproxy-manager.proxy-handshake"
    static let definition = NWProtocolFramer.Definition(implementation: ProxyHandshake.self)

    /// Параметры рукопожатия одного соединения: передаются через параметры обработчика.
    enum Key {
        static let isSocks = "socks"
        static let host = "host"
        static let port = "port"
        static let username = "username"
        static let password = "password"
    }

    /// Что ожидается от прокси.
    private enum Step {
        case connectReply
        case socksMethod
        case socksCredentials
        case socksReply
        /// Туннель готов либо рукопожатие не удалось.
        case finished
    }

    private var step = Step.finished

    init(framer: NWProtocolFramer.Instance) {}

    /// Параметры обработчика для этой цели и этих учётных данных.
    static func options(isSocks: Bool, host: String, port: UInt16, username: String?, password: String?) -> NWProtocolFramer.Options {
        let options = NWProtocolFramer.Options(definition: definition)
        options[Key.isSocks] = isSocks
        options[Key.host] = host
        options[Key.port] = port
        options[Key.username] = username
        options[Key.password] = password
        return options
    }

    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult {
        // Имя узла длиннее 255 байт в запрос SOCKS5 не помещается; проба таких не передаёт.
        guard let host = framer.options[Key.host] as? String, let port = framer.options[Key.port] as? UInt16, host.utf8.count <= 255 else {
            framer.markFailed(error: .posix(.EINVAL))
            return .willMarkReady
        }
        let username = framer.options[Key.username] as? String
        let password = framer.options[Key.password] as? String
        if framer.options[Key.isSocks] as? Bool == true {
            // Способы: «без авторизации» и, если есть учётные данные, «имя и пароль» (RFC 1928).
            framer.writeOutput(data: Data(username == nil ? [5, 1, 0] : [5, 2, 0, 2]))
            step = .socksMethod
        } else {
            // Узел IPv6 — в квадратных скобках.
            let authority = (host.contains(":") ? "[\(host)]" : host) + ":\(port)"
            var head = "CONNECT \(authority) HTTP/1.1\r\nHost: \(authority)\r\n"
            if let username, let password {
                head += "Proxy-Authorization: Basic \(Data("\(username):\(password)".utf8).base64EncodedString())\r\n"
            }
            framer.writeOutput(data: Data((head + "\r\n").utf8))
            step = .connectReply
        }
        return .willMarkReady
    }

    func handleInput(framer: NWProtocolFramer.Instance) -> Int {
        while true {
            switch step {
            case .connectReply:
                // Ответ разбирается по всем накопленным байтам и потребляется, только
                // когда разобран: частями он пришёл или целиком — неважно.
                var parse = HTTPResponseHead.Parse.incomplete
                var needed = 1
                repeat {
                    guard let seen = peek(framer, atLeast: needed, atMost: HTTPResponseHead.headLimit, { bytes in
                        parse = HTTPResponseHead.parse(bytes, wholeHead: true)
                        switch parse {
                        case .interim(let consumed), .final(_, let consumed): return consumed
                        case .incomplete, .malformed: return 0
                        }
                    }) else { return needed }
                    needed = seen + 1
                } while parse == .incomplete
                switch parse {
                case .incomplete, .malformed:
                    return fail(framer, .ECONNREFUSED)
                case .interim:
                    // Промежуточный ответ пропущен: за ним — следующий.
                    continue
                case .final(let status, _):
                    // Туннель устанавливает любой ответ 2xx (RFC 9110, раздел 9.3.6).
                    if (200...299).contains(status) { return finish(framer) }
                    // 407 — прокси не принял учётные данные; запрос не повторяется.
                    return fail(framer, status == 407 ? .EAUTH : .ECONNREFUSED)
                }
            case .socksMethod:
                guard let reply = take(2, from: framer) else { return 2 }
                if reply == [5, 0] {
                    sendSocksRequest(framer)
                } else if reply == [5, 2], let username = framer.options[Key.username] as? String,
                    let password = framer.options[Key.password] as? String, username.utf8.count <= 255, password.utf8.count <= 255
                {
                    // Имя и пароль (RFC 1929).
                    let bytes = [1, UInt8(username.utf8.count)] + Array(username.utf8) + [UInt8(password.utf8.count)] + Array(password.utf8)
                    framer.writeOutput(data: Data(bytes))
                    step = .socksCredentials
                } else {
                    return fail(framer, .EAUTH)
                }
            case .socksCredentials:
                guard let reply = take(2, from: framer) else { return 2 }
                guard reply == [1, 0] else { return fail(framer, .EAUTH) }
                sendSocksRequest(framer)
            case .socksReply:
                // Ответ потребляется только целиком — заголовок вместе с адресом и
                // портом: остаток, пришедший следующим чтением, не принимается за новый ответ.
                var parse = SocksReply.Parse.incomplete(needed: 1)
                while case .incomplete(let needed) = parse {
                    guard peek(framer, atLeast: needed, atMost: SocksReply.maximumLength, { bytes in
                        parse = SocksReply.parse(bytes)
                        if case .accepted(let consumed) = parse { return consumed }
                        return 0
                    }) != nil else { return needed }
                }
                // Адрес в ответе прокси пробе не нужен.
                if case .accepted = parse { return finish(framer) }
                return fail(framer, .ECONNREFUSED)
            case .finished:
                return 0
            }
        }
    }

    /// Запрос соединения с целью: имя узла — адресом вида «доменное имя», адрес — адресом.
    private func sendSocksRequest(_ framer: NWProtocolFramer.Instance) {
        guard let host = framer.options[Key.host] as? String, let port = framer.options[Key.port] as? UInt16 else { return }
        var bytes: [UInt8] = [5, 1, 0]
        if let address = IPv4Address(host) {
            bytes += [1] + Array(address.rawValue)
        } else if let address = IPv6Address(host) {
            bytes += [4] + Array(address.rawValue)
        } else {
            bytes += [3, UInt8(host.utf8.count)] + Array(host.utf8)
        }
        framer.writeOutput(data: Data(bytes + [UInt8(port >> 8), UInt8(port & 0xFF)]))
        step = .socksReply
    }

    /// Показывает разбору накопленные байты, не меньше `least` подряд, и
    /// потребляет столько, сколько разбор вернул. Возвращает число показанных
    /// байт; `nil`, если `least` байт ещё нет. Обработчик соединения отдаёт
    /// подряд не больше одного полученного куска, пока не запрошено больше,
    /// поэтому вызывающий повторяет запрос с большим числом.
    private func peek(_ framer: NWProtocolFramer.Instance, atLeast least: Int, atMost most: Int, _ parse: ([UInt8]) -> Int) -> Int? {
        var seen: Int?
        _ = framer.parseInput(minimumIncompleteLength: least, maximumLength: most) { buffer, _ in
            guard let buffer, buffer.count >= least else { return 0 }
            seen = buffer.count
            return parse(Array(buffer))
        }
        return seen
    }

    /// Читает ровно `count` байт; `nil`, если их ещё нет.
    private func take(_ count: Int, from framer: NWProtocolFramer.Instance) -> [UInt8]? {
        var bytes: [UInt8]?
        _ = framer.parseInput(minimumIncompleteLength: count, maximumLength: count) { buffer, _ in
            guard let buffer, buffer.count >= count else { return 0 }
            bytes = Array(buffer.prefix(count))
            return count
        }
        return bytes
    }

    /// Туннель готов: дальше байты TLS идут сквозь обработчик.
    private func finish(_ framer: NWProtocolFramer.Instance) -> Int {
        step = .finished
        framer.passThroughInput()
        framer.passThroughOutput()
        framer.markReady()
        return 0
    }

    private func fail(_ framer: NWProtocolFramer.Instance, _ code: POSIXErrorCode) -> Int {
        step = .finished
        framer.markFailed(error: .posix(code))
        return 0
    }

    func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message, messageLength: Int, isComplete: Bool) {
        // До готовности туннеля TLS ничего не отправляет; на случай обратного байты не теряются.
        try? framer.writeOutputNoCopy(length: messageLength)
    }

    func wakeup(framer: NWProtocolFramer.Instance) {}

    func stop(framer: NWProtocolFramer.Instance) -> Bool { true }

    func cleanup(framer: NWProtocolFramer.Instance) {}
}
