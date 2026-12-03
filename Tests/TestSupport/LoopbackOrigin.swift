import Foundation

/// Целевой сервер теста на `127.0.0.1`: на каждый запрос отвечает 204 и
/// закрывает соединение. Только loopback; данных запросов не хранит.
public final class LoopbackOrigin: @unchecked Sendable {
    public struct Unavailable: Error {}

    public let port: UInt16
    private let descriptor: Int32

    public init() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(descriptor, generic, length) == 0 && listen(descriptor, 16) == 0 && getsockname(descriptor, generic, &length) == 0
            }
        }
        guard descriptor >= 0, bound else {
            if descriptor >= 0 { close(descriptor) }
            throw Unavailable()
        }
        self.descriptor = descriptor
        port = UInt16(bigEndian: address.sin_port)
        Thread {
            while true {
                let client = accept(descriptor, nil, nil)
                if client < 0 { return }
                var enabled: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
                var buffer = [UInt8](repeating: 0, count: 4096)
                _ = read(client, &buffer, buffer.count)
                _ = "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n".withCString { write(client, $0, strlen($0)) }
                close(client)
            }
        }.start()
    }

    deinit {
        shutdown(descriptor, SHUT_RDWR)
        close(descriptor)
    }

    /// Запрос `GET` к этому серверу через HTTP-прокси на loopback-порту
    /// `proxyPort`; ответ до закрытия соединения, пусто — прокси не ответил за 3 секунды.
    public func getThroughProxy(port proxyPort: UInt16) -> String {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = proxyPort.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let client = socket(AF_INET, SOCK_STREAM, 0)
        guard client >= 0 else { return "" }
        defer { close(client) }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var enabled: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
        guard connected else { return "" }
        let request = "GET http://127.0.0.1:\(port)/generate_204 HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n"
        _ = request.withCString { write(client, $0, strlen($0)) }
        var response = ""
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(client, &buffer, buffer.count)
            if count <= 0 { break }
            response += String(decoding: buffer[0..<count], as: UTF8.self)
        }
        return response
    }
}
