import Foundation
import Network
import Security
import Synchronization

/// Заглушка целевого сервера проверки соединения (R-12): HTTPS только на
/// loopback — `127.0.0.1` и `::1`, один порт. Записывает каждое принятое
/// соединение и каждый полученный запрос.
public final class TargetServer: Sendable {
    public enum Response: Sendable {
        /// Ответ с этим кодом: 204 без тела, остальные — с коротким телом.
        case status(Int)
        case redirect(to: String)
        /// Заданные байты частями, с паузой между ними: каждая часть —
        /// отдельная запись TLS. `closes` — закрыть ли соединение после них.
        case raw([String], closes: Bool = true)
    }

    /// Пауза между частями заданного ответа.
    public static let partPause: DispatchTimeInterval = .milliseconds(150)

    /// Полученный запрос.
    public struct Request: Sendable, Equatable {
        public var method: String
        /// Путь с параметрами, как в строке запроса.
        public var target: String
        /// Заголовки в порядке получения; имена — строчными буквами.
        public var headers: [(name: String, value: String)]
        /// Сколько байт пришло после заголовков.
        public var bodyBytes: Int

        public static func == (left: Request, right: Request) -> Bool {
            left.method == right.method && left.target == right.target && left.bodyBytes == right.bodyBytes
                && left.headers.map(\.name) == right.headers.map(\.name) && left.headers.map(\.value) == right.headers.map(\.value)
        }
    }

    public struct NotReady: Error {}

    private struct State {
        var connectionPorts: [UInt16] = []
        var requests: [Request] = []
    }

    /// Журнал: принятые соединения и полученные запросы.
    private final class Journal: Sendable {
        let state = Mutex(State())
    }

    public let port: UInt16
    /// Слушатели на `127.0.0.1` и на `::1`.
    private let listeners: [NWListener]
    private let queue = DispatchQueue(label: "wpm.probe-stubs.target")
    private let journal = Journal()

    public init(certificate: TestCertificate, response: Response = .status(204)) throws {
        let journal = journal
        let queue = queue
        /// Слушатель, привязанный к одному адресу loopback: наружу порт не открывается.
        func listen(on host: NWEndpoint.Host, port: NWEndpoint.Port) throws -> NWListener {
            let tls = NWProtocolTLS.Options()
            guard let identity = sec_identity_create(certificate.identity) else { throw NotReady() }
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
            let parameters = NWParameters(tls: tls)
            parameters.requiredLocalEndpoint = .hostPort(host: host, port: port)
            parameters.acceptLocalOnly = true
            // Один порт на двух адресах loopback: без этого второй слушатель получает «адрес занят».
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters)
            let ready = DispatchSemaphore(value: 0)
            let isReady = Mutex(false)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    isReady.withLock { $0 = true }
                    ready.signal()
                case .failed, .cancelled, .waiting: ready.signal()
                default: break
                }
            }
            listener.newConnectionHandler = { connection in
                // Принятое соединение записывается до согласования TLS.
                if case .hostPort(_, let port) = connection.endpoint { journal.state.withLock { $0.connectionPorts.append(port.rawValue) } }
                connection.start(queue: queue)
                Self.receive(connection, collected: Data(), response: response, journal: journal, queue: queue)
            }
            listener.start(queue: queue)
            guard ready.wait(timeout: .now() + 5) == .success, isReady.withLock({ $0 }), listener.port != nil else {
                listener.cancel()
                throw NotReady()
            }
            return listener
        }
        let first = try listen(on: .ipv4(.loopback), port: .any)
        guard let port = first.port else { throw NotReady() }
        do {
            listeners = [first, try listen(on: .ipv6(.loopback), port: port)]
        } catch {
            first.cancel()
            throw error
        }
        self.port = port.rawValue
    }

    deinit { for listener in listeners { listener.cancel() } }

    /// Порты клиента принятых соединений.
    public var connectionPorts: [UInt16] { journal.state.withLock { $0.connectionPorts } }
    public var requests: [Request] { journal.state.withLock { $0.requests } }

    /// Отправляет части по одной; после последней закрывает соединение, если задано.
    private static func send(_ parts: ArraySlice<String>, closes: Bool, over connection: NWConnection, queue: DispatchQueue) {
        guard let part = parts.first else {
            if closes { connection.cancel() }
            return
        }
        connection.send(content: Data(part.utf8), completion: .contentProcessed { _ in
            queue.asyncAfter(deadline: .now() + partPause) { send(parts.dropFirst(), closes: closes, over: connection, queue: queue) }
        })
    }

    private static func receive(_ connection: NWConnection, collected: Data, response: Response, journal: Journal, queue: DispatchQueue) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            var collected = collected
            if let data { collected.append(data) }
            guard let end = collected.range(of: Data("\r\n\r\n".utf8)) else {
                if isComplete || error != nil { return connection.cancel() }
                return receive(connection, collected: collected, response: response, journal: journal, queue: queue)
            }
            let lines = String(decoding: collected[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let parts = lines[0].split(separator: " ").map(String.init)
            let headers = lines.dropFirst().compactMap { line -> (name: String, value: String)? in
                guard let colon = line.firstIndex(of: ":") else { return nil }
                return (line[..<colon].lowercased(), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            }
            journal.state.withLock {
                $0.requests.append(
                    Request(
                        method: parts.first ?? "", target: parts.count > 1 ? parts[1] : "", headers: headers,
                        bodyBytes: collected.count - end.upperBound))
            }
            if case .raw(let parts, let closes) = response {
                return send(parts[...], closes: closes, over: connection, queue: queue)
            }
            let text: String
            switch response {
            case .status(204): text = "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n"
            case .status(let code): text = "HTTP/1.1 \(code) Status\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
            case .redirect(let location):
                text = "HTTP/1.1 302 Found\r\nLocation: \(location)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            case .raw: return
            }
            connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
