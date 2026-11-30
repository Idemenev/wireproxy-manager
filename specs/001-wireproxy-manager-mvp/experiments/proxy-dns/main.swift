// dnsprobe — минимальная экспериментальная программа. Не является частью
// Wireproxy Manager.
//
// Выполняет один HTTPS-запрос через URLSession и печатает, что получил
// локальный прокси-заглушка. Режимы: direct — без прокси (контроль: запрос к
// системному DNS должен появиться); http и socks — через заглушку на
// 127.0.0.1; down — прокси указан, но порт закрыт.
// Имя хоста — случайное в зоне .invalid: во внешнюю сеть запрос уйти не может.

import Foundation
import Network

setvbuf(stdout, nil, _IOLBF, 0)
let mode = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "direct"
let host = "wpm-\(UUID().uuidString.lowercased().prefix(12)).invalid"
print("pid \(getpid()), mode \(mode), host \(host)")

func listen() -> (fd: Int32, port: UInt16) {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    addr.sin_port = 0
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &addr) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            guard bind(fd, sa, len) == 0, Darwin.listen(fd, 8) == 0 else { fatalError("listen") }
            getsockname(fd, sa, &len)
        }
    }
    return (fd, UInt16(bigEndian: addr.sin_port))
}

func readBytes(_ fd: Int32, _ count: Int) -> [UInt8] {
    var out: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: count)
    while out.count < count {
        let n = read(fd, &buffer, count - out.count)
        if n <= 0 { break }
        out += buffer[0..<n]
    }
    return out
}

func serve(_ listener: Int32, socks: Bool) {
    Thread.detachNewThread {
        while true {
            let fd = accept(listener, nil, nil)
            if fd < 0 { return }
            if socks {
                let hello = readBytes(fd, 2)
                guard hello.count == 2 else { print("proxy: connection closed before greeting"); close(fd); continue }
                _ = readBytes(fd, Int(hello[1]))
                _ = write(fd, [5, 0] as [UInt8], 2)
                let head = readBytes(fd, 4)
                guard head.count == 4 else { print("proxy: no request"); close(fd); continue }
                switch head[3] {
                case 3:
                    let n = readBytes(fd, 1)
                    let name = String(decoding: readBytes(fd, Int(n.first ?? 0)), as: UTF8.self)
                    print("proxy: SOCKS5 request, address type 3 (domain name): \(name)")
                case 1: print("proxy: SOCKS5 request, address type 1 (IPv4 address): name was resolved locally")
                case 4: print("proxy: SOCKS5 request, address type 4 (IPv6 address): name was resolved locally")
                default: print("proxy: SOCKS5 request, address type \(head[3])")
                }
                _ = write(fd, [5, 1, 0, 1, 0, 0, 0, 0, 0, 0] as [UInt8], 10)
            } else {
                var buffer = [UInt8](repeating: 0, count: 2048)
                let n = read(fd, &buffer, buffer.count)
                let line = String(decoding: buffer[0..<max(n, 0)], as: UTF8.self).split(separator: "\r\n").first ?? ""
                print("proxy: HTTP request line: \(line)")
                let reply = Array("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n".utf8)
                _ = write(fd, reply, reply.count)
            }
            close(fd)
        }
    }
}

let config = URLSessionConfiguration.ephemeral
config.timeoutIntervalForRequest = 5
config.timeoutIntervalForResource = 5
config.requestCachePolicy = .reloadIgnoringLocalCacheData

if mode != "direct" {
    var port: UInt16
    if mode == "down" {
        let l = listen(); port = l.port; close(l.fd)        // порт заведомо закрыт
    } else {
        let l = listen(); port = l.port; serve(l.fd, socks: mode == "socks")
    }
    let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
    var proxy = mode == "socks" ? ProxyConfiguration(socksv5Proxy: endpoint)
                                : ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: nil)
    proxy.allowFailover = false
    config.proxyConfigurations = [proxy]
    print("proxy configured at 127.0.0.1:\(port), failover disabled")
}

let done = DispatchSemaphore(value: 0)
let task = URLSession(configuration: config).dataTask(with: URL(string: "https://\(host)/")!) { _, response, error in
    if let error = error as NSError? {
        print("client: error \(error.domain) \(error.code)")
    } else {
        print("client: response \((response as? HTTPURLResponse)?.statusCode ?? -1)")
    }
    done.signal()
}
task.resume()
done.wait()
usleep(300_000)
