import CryptoKit
import Foundation
import Testing
import TestSupport

/// Проверка тестовой заглушки (contracts/process-launch.md, «Тестовая заглушка»):
/// на неё опираются тесты запуска, остановки и принадлежности процесса.
@Suite struct FakeWireproxyTests {
    static let config = Data("[Interface]\nPrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=\n".utf8)

    struct Started {
        var process: Process
        var output: Pipe
    }

    /// Запускает заглушку с явным окружением и конфигурацией через stdin.
    static func start(
        _ fake: FakeWireproxyInstallation, arguments: [String], environment: [String: String] = [:], input: Data = config
    ) throws -> Started {
        let process = Process()
        process.executableURL = fake.executableURL
        process.arguments = arguments
        process.environment = environment
        let stdin = Pipe()
        let output = Pipe()
        process.standardInput = stdin
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        stdin.fileHandleForWriting.write(input)
        try stdin.fileHandleForWriting.close()
        return Started(process: process, output: output)
    }

    static func stop(_ process: Process) {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
    }

    static func waitForExit(_ process: Process, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { usleep(5000) }
        return !process.isRunning
    }

    @Test func checkModePrintsConfigOKAndJournalsInputArgumentsAndEnvironment() throws {
        let fake = try FakeWireproxyInstallation()
        let environment = ["WIREPROXY_MANAGER_HTTP_PASSWORD_1": "wpm-test-password"]
        let before = Date().timeIntervalSince1970

        let started = try Self.start(fake, arguments: ["-n", "-c", "/dev/stdin"], environment: environment)
        let output = started.output.fileHandleForReading.readDataToEndOfFile()
        started.process.waitUntilExit()

        #expect(String(decoding: output, as: UTF8.self) == "Config OK\n")
        #expect(started.process.terminationStatus == 0)
        let entry = try #require(try fake.journal().first)
        #expect(try fake.journal().count == 1)
        #expect(entry.mode == "check")
        #expect(entry.pid == started.process.processIdentifier)
        #expect(entry.arguments == ["-n", "-c", "/dev/stdin"])
        #expect(entry.environment == environment)
        #expect(entry.inputBytes == Self.config.count)
        #expect(entry.inputSHA256 == SHA256.hash(data: Self.config).map { String(format: "%02x", $0) }.joined())
        #expect(entry.time >= before && entry.time <= Date().timeIntervalSince1970)
    }

    @Test func checkModeFollowsTheGivenOutputCodeAndVolume() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"check": {"output": "invalid key wpm-test-secret\n", "exitCode": 1, "outputBytes": 1000000}}"#)

        let started = try Self.start(fake, arguments: ["-n", "-c", "/dev/stdin"])
        let output = started.output.fileHandleForReading.readDataToEndOfFile()
        started.process.waitUntilExit()

        #expect(started.process.terminationStatus == 1)
        #expect(output.starts(with: Data("invalid key wpm-test-secret\n".utf8)))
        #expect(output.count == "invalid key wpm-test-secret\n".utf8.count + 1_000_000)
    }

    @Test func checkModeCanHang() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"check": {"hang": true}}"#)

        let started = try Self.start(fake, arguments: ["-n", "-c", "/dev/stdin"])
        defer { Self.stop(started.process) }

        #expect(try fake.waitForJournal(count: 1).count == 1)
        #expect(!Self.waitForExit(started.process, timeout: 0.3))
    }

    @Test func runModeWaitsForInterruptAndExitsWithCodeZero() throws {
        let fake = try FakeWireproxyInstallation()
        let started = try Self.start(fake, arguments: ["-c", "/dev/stdin"])
        defer { Self.stop(started.process) }

        let entry = try #require(try fake.waitForJournal(count: 1).first)
        #expect(entry.mode == "run")
        #expect(entry.arguments == ["-c", "/dev/stdin"])
        #expect(entry.environment.isEmpty)
        #expect(!Self.waitForExit(started.process, timeout: 0.2))

        kill(started.process.processIdentifier, SIGINT)
        #expect(Self.waitForExit(started.process))
        #expect(started.process.terminationReason == .exit)
        #expect(started.process.terminationStatus == 0)
    }

    @Test func runModeExitsWithTheGivenCode() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"run": {"exitAfterMilliseconds": 50, "exitCode": 3}}"#)

        let started = try Self.start(fake, arguments: ["-c", "/dev/stdin"])
        defer { Self.stop(started.process) }

        #expect(Self.waitForExit(started.process))
        #expect(started.process.terminationReason == .exit)
        #expect(started.process.terminationStatus == 3)
    }

    @Test func runModeTerminatesByTheGivenSignal() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"run": {"exitAfterMilliseconds": 50, "raiseSignal": 15}}"#)

        let started = try Self.start(fake, arguments: ["-c", "/dev/stdin"])
        defer { Self.stop(started.process) }

        #expect(Self.waitForExit(started.process))
        #expect(started.process.terminationReason == .uncaughtSignal)
        #expect(started.process.terminationStatus == SIGTERM)
    }

    @Test func runModeCanIgnoreInterrupt() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"run": {"ignoreInterrupt": true}}"#)

        let started = try Self.start(fake, arguments: ["-c", "/dev/stdin"])
        defer { Self.stop(started.process) }
        _ = try fake.waitForJournal(count: 1)

        kill(started.process.processIdentifier, SIGINT)
        #expect(!Self.waitForExit(started.process, timeout: 0.3))

        kill(started.process.processIdentifier, SIGKILL)
        #expect(Self.waitForExit(started.process))
        #expect(started.process.terminationReason == .uncaughtSignal)
    }

    @Test func runModeCanReplaceItselfThroughExec() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"run": {"execPath": "/bin/sleep", "execArguments": ["30"]}}"#)

        let started = try Self.start(fake, arguments: ["-c", "/dev/stdin"])
        defer { Self.stop(started.process) }
        _ = try fake.waitForJournal(count: 1)

        // PID прежний, программа другая.
        var path = [CChar](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(5)
        var current = ""
        while Date() < deadline, current != "/bin/sleep" {
            proc_pidpath(started.process.processIdentifier, &path, UInt32(path.count))
            current = path.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            usleep(5000)
        }
        #expect(current == "/bin/sleep")
        #expect(started.process.isRunning)
    }

    // MARK: - HTTP-прокси заглушки

    static func loopbackListener() throws -> (descriptor: Int32, port: UInt16) {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(descriptor, generic, length) == 0 && listen(descriptor, 8) == 0
                    && getsockname(descriptor, generic, &length) == 0
            }
        }
        try #require(descriptor >= 0 && bound)
        return (descriptor, UInt16(bigEndian: address.sin_port))
    }

    /// Целевой сервер теста: на каждый запрос отвечает 204 и записывает строку запроса.
    final class OriginServer: @unchecked Sendable {
        let port: UInt16
        private let descriptor: Int32
        private let lock = NSLock()
        private var lines: [String] = []

        init() throws {
            (descriptor, port) = try FakeWireproxyTests.loopbackListener()
            Thread { [self] in
                while true {
                    let client = accept(descriptor, nil, nil)
                    if client < 0 { return }
                    var enabled: Int32 = 1
                    setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    let count = read(client, &buffer, buffer.count)
                    if count > 0 {
                        let text = String(decoding: buffer[0..<count], as: UTF8.self)
                        lock.withLock { lines.append(text.components(separatedBy: "\r\n")[0]) }
                    }
                    _ = "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n".withCString { write(client, $0, strlen($0)) }
                    close(client)
                }
            }.start()
        }

        deinit { close(descriptor) }

        var requestLines: [String] { lock.withLock { lines } }
    }

    /// Отправляет байты на loopback-порт и читает ответ до закрытия соединения.
    static func exchange(port: UInt16, steps: [String]) -> String {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        // Адрес может ещё не слушаться: попытки повторяются, каждая — новым сокетом.
        let deadline = Date().addingTimeInterval(5)
        var descriptor: Int32 = -1
        while descriptor < 0, Date() < deadline {
            let candidate = socket(AF_INET, SOCK_STREAM, 0)
            let connected = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(candidate, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
            if connected {
                descriptor = candidate
            } else {
                close(candidate)
                usleep(10000)
            }
        }
        guard descriptor >= 0 else { return "" }
        defer { close(descriptor) }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        var response = ""
        var buffer = [UInt8](repeating: 0, count: 4096)
        for (index, step) in steps.enumerated() {
            _ = step.withCString { write(descriptor, $0, strlen($0)) }
            // После промежуточного шага читается один ответ, после последнего — всё до закрытия.
            repeat {
                let count = read(descriptor, &buffer, buffer.count)
                if count <= 0 { return response }
                response += String(decoding: buffer[0..<count], as: UTF8.self)
            } while index == steps.count - 1
        }
        return response
    }

    @Test func httpProxyPassesRequestsToTheTarget() throws {
        let origin = try OriginServer()
        let reserved = try Self.loopbackListener()
        close(reserved.descriptor)
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"run": {"httpProxy": "127.0.0.1:\#(reserved.port)"}}"#)
        let started = try Self.start(fake, arguments: ["-c", "/dev/stdin"])
        defer { Self.stop(started.process) }

        let plain = Self.exchange(
            port: reserved.port,
            steps: ["GET http://127.0.0.1:\(origin.port)/generate_204?probe=1 HTTP/1.1\r\nHost: 127.0.0.1:\(origin.port)\r\n\r\n"])
        #expect(plain.hasPrefix("HTTP/1.1 204"))

        let tunnelled = Self.exchange(
            port: reserved.port,
            steps: [
                "CONNECT 127.0.0.1:\(origin.port) HTTP/1.1\r\nHost: 127.0.0.1:\(origin.port)\r\n\r\n",
                "GET /through-tunnel HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
            ])
        #expect(tunnelled.hasPrefix("HTTP/1.1 200 Connection established\r\n\r\n"))
        #expect(tunnelled.contains("HTTP/1.1 204"))

        #expect(origin.requestLines == ["GET /generate_204?probe=1 HTTP/1.1", "GET /through-tunnel HTTP/1.1"])
    }
}
