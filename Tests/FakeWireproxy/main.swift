// FakeWireproxy — тестовая заглушка wireproxy (contracts/process-launch.md, «Тестовая заглушка»).
//
// Настоящего туннеля не поднимает. Соблюдает контракт запуска: читает
// конфигурацию из файла, названного после `-c` (обычно `/dev/stdin`), и
// записывает в журнал теста контрольную сумму прочитанного, аргументы,
// окружение и время вызова.
//
// Поведение задаёт файл `fake-wireproxy.control.json` рядом с исполняемым
// файлом; журнал — `fake-wireproxy.journal.jsonl` там же. Окружение и
// аргументы для управления не используются: их состав проверяют тесты.
// Без файла управления: режим `-n` печатает `Config OK` и завершается с
// кодом 0; рабочий режим ждёт `SIGINT` и завершается с кодом 0.

import CryptoKit
import Foundation

struct Control: Decodable {
    struct Run: Decodable {
        /// Строки, которые заглушка пишет в stderr после запуска.
        var stderrLines: [String]?
        /// Через сколько миллисекунд завершиться самой; без значения — ждать сигнала.
        var exitAfterMilliseconds: Int?
        /// Код завершения — и при завершении самой, и по `SIGINT`.
        var exitCode: Int32?
        /// Завершиться от этого сигнала вместо кода завершения.
        var raiseSignal: Int32?
        var ignoreInterrupt: Bool?
        /// Заменить себя другой программой через `exec`.
        var execPath: String?
        var execArguments: [String]?
        /// Адрес простого HTTP-прокси, например `127.0.0.1:18088`.
        var httpProxy: String?
        /// Прокси для проверки соединения (TR-008, SC-014).
        var proxies: [Proxy]?
        /// Записи в stderr по порядку, в отдельном потоке после запуска прокси (TR-005, SC-024, R-25).
        /// Итог вызовов записи — в `fake-wireproxy.writes.json`.
        var writes: [Write]?
        /// Доля одного логического ядра, которую занимает заглушка: 0 — 1 (TR-004, R-18).
        var cpuShare: Double?
        /// Объём памяти, который заглушка выделяет, заполняет и удерживает, байт (R-17).
        var holdBytes: Int?
    }

    /// Одна запись в stderr. Заглушка пишет её одним вызовом записи либо
    /// частями и не повторяет вызов, завершившийся ошибкой.
    struct Write: Decodable {
        /// Текст записи как есть: перевод строки — часть текста.
        var text: String?
        /// Вместо текста — столько байт `a` и перевод строки (длинные записи).
        var bytes: Int?
        /// Разделить запись на столько вызовов записи.
        var parts: Int?
        /// Номера частей с нуля, которые не пишутся: потеря части строки.
        var skipParts: [Int]?
        /// Повторить запись столько раз.
        var count: Int?
        /// Повторять, пока вызов записи не вернёт ошибку: очередь переполнена.
        var untilFailure: Bool?
        /// Темп повторов: записей в секунду.
        var perSecond: Int?
        /// Пауза после этой записи.
        var pauseMilliseconds: Int?
    }

    struct Proxy: Decodable {
        /// `http` либо `socks5`.
        var kind: String
        /// Loopback-адрес, например `127.0.0.1:18088`.
        var address: String
        /// Имя и пароль, которых прокси требует; без них доступ открыт.
        var username: String?
        var password: String?
        /// Принимает соединение и молчит.
        var silent: Bool?
        /// Порт закрыт: прокси не слушает.
        var closed: Bool?
        /// Узел, с которым прокси соединяется вместо названной цели: имя «разрешает»
        /// сам прокси. Названная цель и её порт остаются в журнале.
        var forwardTo: String?
        /// Ответ на запрос соединения с целью вместо обычного ответа об успехе:
        /// части уходят по одной, с паузой между ними. Для `http` — текст,
        /// для `socks5` — байты шестнадцатеричной записью.
        var replyParts: [String]?
        /// После заданного ответа закрыть соединение, не соединяясь с целью.
        var closeAfterReply: Bool?
    }

    struct Check: Decodable {
        /// Вывод в stdout; без значения — `Config OK`.
        var output: String?
        var exitCode: Int32?
        /// Дополнительный вывод заданного объёма в байтах.
        var outputBytes: Int?
        /// Не завершаться.
        var hang: Bool?
        /// Перед ответом записать в файл заданное содержимое: изменение
        /// конфигурации между проверкой и запуском.
        var writeFilePath: String?
        var writeFileContent: String?
        /// Перед ответом заменить цель символической ссылки.
        var relinkPath: String?
        var relinkTarget: String?
    }

    var run: Run?
    var check: Check?
}

struct JournalEntry: Encodable {
    var time: Double
    var pid: Int32
    var mode: String
    var arguments: [String]
    var environment: [String: String]
    var inputSHA256: String
    var inputBytes: Int
}

let executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
let directory = executableURL.deletingLastPathComponent()
let controlURL = directory.appendingPathComponent("fake-wireproxy.control.json")
let journalURL = directory.appendingPathComponent("fake-wireproxy.journal.jsonl")

func writeAll(_ descriptor: Int32, _ data: Data) {
    data.withUnsafeBytes { buffer in
        var offset = 0
        while offset < buffer.count {
            let written = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
            if written <= 0 { return }
            offset += written
        }
    }
}

func appendToJournal(_ entry: JournalEntry) {
    guard var line = try? JSONEncoder().encode(entry) else { return }
    line.append(0x0A)
    let descriptor = open(journalURL.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { return }
    writeAll(descriptor, line)
    close(descriptor)
}

/// Окружение, с которым процесс создан, по сведениям ядра. `ProcessInfo` для
/// этого не годится: системные библиотеки добавляют в окружение процесса
/// собственную переменную уже после запуска.
func launchEnvironment() -> [String: String] {
    var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, getpid()]
    var size = 0
    guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 4 else { return [:] }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0 else { return [:] }
    let argumentCount = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
    // После счётчика: путь программы, заполнение нулями, аргументы, окружение.
    // Окружение кончается пустой строкой; за ней идут служебные строки системы.
    var index = 4
    func nextString() -> String {
        let end = buffer[index..<size].firstIndex(of: 0) ?? size
        defer { index = min(end + 1, size) }
        return String(decoding: buffer[index..<end], as: UTF8.self)
    }
    _ = nextString()
    while index < size, buffer[index] == 0 { index += 1 }
    for _ in 0..<argumentCount where index < size { _ = nextString() }
    var result: [String: String] = [:]
    while index < size {
        let entry = nextString()
        if entry.isEmpty { break }
        guard let separator = entry.firstIndex(of: "=") else { continue }
        result[String(entry[..<separator])] = String(entry[entry.index(after: separator)...])
    }
    return result
}

func sleepForever() -> Never {
    while true { pause() }
}

// MARK: - Простой HTTP-прокси

func readHead(_ descriptor: Int32) -> (head: String, rest: Data)? {
    var collected = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    let terminator = Data("\r\n\r\n".utf8)
    while collected.count < 65536 {
        let count = read(descriptor, &buffer, buffer.count)
        if count <= 0 { return nil }
        collected.append(buffer, count: count)
        if let range = collected.range(of: terminator) {
            let head = String(decoding: collected[..<range.lowerBound], as: UTF8.self)
            return (head, collected[range.upperBound...])
        }
    }
    return nil
}

func connectTCP(host: String, port: String) -> Int32? {
    var hints = addrinfo()
    hints.ai_socktype = SOCK_STREAM
    var list: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, port, &hints, &list) == 0, let first = list else { return nil }
    defer { freeaddrinfo(list) }
    var candidate: UnsafeMutablePointer<addrinfo>? = first
    while let info = candidate {
        let descriptor = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
        if descriptor >= 0 {
            if connect(descriptor, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 { return descriptor }
            close(descriptor)
        }
        candidate = info.pointee.ai_next
    }
    return nil
}

/// Пересылает байты из `source` в `destination`, пока источник не закроется.
func pump(from source: Int32, to destination: Int32) {
    var buffer = [UInt8](repeating: 0, count: 16384)
    while true {
        let count = read(source, &buffer, buffer.count)
        if count <= 0 { break }
        writeAll(destination, Data(buffer[0..<count]))
    }
    shutdown(destination, SHUT_WR)
}

func splitHostPort(_ text: String, defaultPort: String) -> (host: String, port: String) {
    if text.hasPrefix("["), let end = text.firstIndex(of: "]") {
        let host = String(text[text.index(after: text.startIndex)..<end])
        let rest = text[text.index(after: end)...]
        return (host, rest.hasPrefix(":") ? String(rest.dropFirst()) : defaultPort)
    }
    guard let colon = text.lastIndex(of: ":") else { return (text, defaultPort) }
    return (String(text[..<colon]), String(text[text.index(after: colon)...]))
}

/// Запись журнала соединений прокси: одно принятое соединение.
struct ConnectionEntry: Encodable {
    var proxy: String
    var clientPort: UInt16
    var username: String?
    var password: String?
    var target: String?
    var targetKind: String?
    var targetPort: UInt16?
    var outgoingPort: UInt16?
    var outcome: String
    /// Заголовок запроса HTTP-прокси, как он получен.
    var requestHead: String?
}

/// Пауза между частями заданного ответа: части приходят клиенту отдельными чтениями.
let replyPause: UInt32 = 150_000

/// Отправляет заданный ответ частями; сегменты не склеиваются.
func sendParts(_ parts: [Data], to client: Int32) {
    var enabled: Int32 = 1
    setsockopt(client, IPPROTO_TCP, TCP_NODELAY, &enabled, socklen_t(MemoryLayout<Int32>.size))
    for (index, part) in parts.enumerated() {
        if index > 0 { usleep(replyPause) }
        writeAll(client, part)
    }
}

/// Байты из шестнадцатеричной записи.
func bytes(hex: String) -> Data {
    var data = Data()
    var index = hex.startIndex
    while let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex), let byte = UInt8(hex[index..<next], radix: 16) {
        data.append(byte)
        index = next
    }
    return data
}

let connectionsURL = directory.appendingPathComponent("fake-wireproxy.connections.jsonl")
let connectionsLock = NSLock()

func record(_ entry: ConnectionEntry) {
    guard var line = try? JSONEncoder().encode(entry) else { return }
    line.append(0x0A)
    connectionsLock.withLock {
        let descriptor = open(connectionsURL.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return }
        writeAll(descriptor, line)
        close(descriptor)
    }
}

let closuresURL = directory.appendingPathComponent("fake-wireproxy.closures.txt")
let writesURL = directory.appendingPathComponent("fake-wireproxy.writes.json")

/// Занимает долю `share` одного ядра: работа набирается до этой доли от
/// времени, прошедшего с начала, а пересып короткого сна возмещается работой.
func burn(share: Double) -> Never {
    let start = DispatchTime.now().uptimeNanoseconds
    var busy: UInt64 = 0
    while true {
        let now = DispatchTime.now().uptimeNanoseconds
        if Double(busy) < Double(now - start) * share {
            let slice = now
            var spin: UInt64 = 0
            while DispatchTime.now().uptimeNanoseconds - slice < 1_000_000 { spin &+= 1 }
            busy += DispatchTime.now().uptimeNanoseconds - slice
        } else {
            usleep(1_000)
        }
    }
}

/// Итог записей в stderr: сколько вызовов записи сделано, сколько завершилось
/// ошибкой, код первой ошибки и самый долгий вызов — ждала ли запись.
struct WritesReport: Encodable {
    var calls = 0
    var failures = 0
    var firstFailureErrno: Int32?
    var lastErrno: Int32?
    var longestCallNanoseconds: UInt64 = 0
    /// Монотонное время (`DispatchTime`, общее для процессов) начала первого и конца последнего вызова записи.
    var firstCallStartedNanoseconds: UInt64?
    var lastCallEndedNanoseconds: UInt64?
    /// Сколько записей списка уже выполнено: отчёт обновляется после каждой.
    var entries = 0
    /// По каждой выполненной записи списка: сколько вызовов отклонено и код первой ошибки.
    var entryFailures: [Int] = []
    var entryErrnos: [Int32?] = []
    var finished = false

    func save() {
        if let data = try? JSONEncoder().encode(self) { try? data.write(to: writesURL, options: .atomic) }
    }
}

/// Пишет записи по порядку и сообщает итог тесту файлом.
func performWrites(_ writes: [Control.Write]) {
    var report = WritesReport()
    func call(_ data: Data) -> Bool {
        let started = DispatchTime.now().uptimeNanoseconds
        let written = data.withUnsafeBytes { write(STDERR_FILENO, $0.baseAddress, $0.count) }
        let code = errno
        let ended = DispatchTime.now().uptimeNanoseconds
        if report.firstCallStartedNanoseconds == nil { report.firstCallStartedNanoseconds = started }
        report.lastCallEndedNanoseconds = ended
        report.longestCallNanoseconds = max(report.longestCallNanoseconds, ended - started)
        report.calls += 1
        guard written < 0 else { return true }
        report.failures += 1
        report.lastErrno = code
        if report.firstFailureErrno == nil { report.firstFailureErrno = code }
        return false
    }
    for entry in writes {
        let record = entry.text.map { Data($0.utf8) } ?? Data(repeating: 0x61, count: entry.bytes ?? 0) + Data([0x0A])
        let parts = max(1, entry.parts ?? 1)
        let size = (record.count + parts - 1) / parts
        let skipped = Set(entry.skipParts ?? [])
        let interval = entry.perSecond.map { 1_000_000_000 / UInt64(max(1, $0)) }
        let start = DispatchTime.now().uptimeNanoseconds
        let failuresBefore = report.failures
        var firstErrno: Int32?
        var index = 0
        while entry.untilFailure == true || index < max(1, entry.count ?? 1) {
            if let interval {
                // Темп выдерживается по часам: запись не догоняет отставание пачкой.
                let due = start + UInt64(index) * interval
                let now = DispatchTime.now().uptimeNanoseconds
                if due > now { usleep(UInt32((due - now) / 1000)) }
            }
            var failed = false
            for part in 0..<parts where !skipped.contains(part) {
                let chunk = record.subdata(in: min(record.count, part * size)..<min(record.count, (part + 1) * size))
                if !chunk.isEmpty, !call(chunk) {
                    if !failed, firstErrno == nil { firstErrno = report.lastErrno }
                    failed = true
                }
            }
            index += 1
            if entry.untilFailure == true, failed { break }
            // Предохранитель: очередь так и не переполнилась.
            if entry.untilFailure == true, index >= 1_000_000 { break }
        }
        report.entries += 1
        report.entryFailures.append(report.failures - failuresBefore)
        report.entryErrnos.append(report.failures > failuresBefore ? firstErrno : nil)
        report.save()
        if let pause = entry.pauseMilliseconds { usleep(UInt32(max(0, pause)) * 1000) }
    }
    report.finished = true
    report.save()
}

/// Клиент закрыл соединение с молчащим прокси: порт клиента — отдельной строкой.
func recordClosure(_ clientPort: UInt16) {
    connectionsLock.withLock {
        let descriptor = open(closuresURL.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return }
        writeAll(descriptor, Data("\(clientPort)\n".utf8))
        close(descriptor)
    }
}

/// Порт сокета: свой либо другой стороны.
func port(of descriptor: Int32, peer: Bool) -> UInt16 {
    var storage = sockaddr_storage()
    var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
    let found = withUnsafeMutablePointer(to: &storage) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            (peer ? getpeername(descriptor, $0, &length) : getsockname(descriptor, $0, &length)) == 0
        }
    }
    guard found else { return 0 }
    let family = storage.ss_family
    return withUnsafePointer(to: &storage) { pointer in
        if family == sa_family_t(AF_INET6) {
            return pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin6_port) }
        }
        return pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
    }
}

/// Чем клиент назвал цель: именем узла либо адресом.
func targetKind(_ host: String) -> String {
    var buffer = in6_addr()
    if host.contains(":"), inet_pton(AF_INET6, host, &buffer) == 1 { return "ipv6" }
    var address = in_addr()
    return inet_pton(AF_INET, host, &address) == 1 ? "ipv4" : "name"
}

/// Пересылает байты в обе стороны до закрытия.
func relay(_ client: Int32, _ upstream: Int32) {
    let back = Thread { pump(from: upstream, to: client) }
    back.start()
    pump(from: client, to: upstream)
    while !back.isFinished { usleep(1000) }
}

func serveProxyClient(_ client: Int32, _ proxy: Control.Proxy? = nil) {
    defer { close(client) }
    var entry = ConnectionEntry(proxy: "http", clientPort: port(of: client, peer: true), outcome: "refused")
    var recorded = proxy == nil
    defer { if !recorded { record(entry) } }
    guard let request = readHead(client) else { return }
    entry.requestHead = request.head
    var lines = request.head.components(separatedBy: "\r\n")
    let parts = lines[0].split(separator: " ").map(String.init)
    guard parts.count == 3 else { return }
    let refuse = { writeAll(client, Data("HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\n\r\n".utf8)) }

    // Предъявленные имя и пароль: заголовок `Proxy-Authorization: Basic …`.
    let prefix = "proxy-authorization: basic "
    if let header = lines.first(where: { $0.lowercased().hasPrefix(prefix) }),
        let decoded = Data(base64Encoded: String(header.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)),
        let separator = decoded.firstIndex(of: UInt8(ascii: ":"))
    {
        entry.username = String(decoding: decoded[..<separator], as: UTF8.self)
        entry.password = String(decoding: decoded[decoded.index(after: separator)...], as: UTF8.self)
    }
    if let required = proxy?.username, entry.username != required || entry.password != proxy?.password {
        let challenge = "HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"fake-wireproxy\"\r\n"
        writeAll(client, Data((challenge + "Content-Length: 0\r\nConnection: close\r\n\r\n").utf8))
        return
    }

    let upstream: Int32
    if parts[0] == "CONNECT" {
        let target = splitHostPort(parts[1], defaultPort: "443")
        entry.target = target.host
        entry.targetKind = targetKind(target.host)
        entry.targetPort = UInt16(target.port)
        if proxy?.closeAfterReply == true {
            entry.outcome = "closed"
            return sendParts((proxy?.replyParts ?? []).map { Data($0.utf8) }, to: client)
        }
        entry.outcome = "unreachable"
        guard let connected = connectTCP(host: proxy?.forwardTo ?? target.host, port: target.port) else { return refuse() }
        entry.outgoingPort = port(of: connected, peer: false)
        entry.outcome = "connected"
        // Запись о туннеле делается сразу: тест видит её, не дожидаясь закрытия соединения.
        if !recorded { record(entry) }
        recorded = true
        upstream = connected
        if let parts = proxy?.replyParts {
            sendParts(parts.map { Data($0.utf8) }, to: client)
        } else {
            writeAll(client, Data("HTTP/1.1 200 Connection established\r\n\r\n".utf8))
        }
        writeAll(upstream, request.rest)
    } else {
        guard let url = URLComponents(string: parts[1]), url.scheme == "http", let host = url.host else { return refuse() }
        guard let connected = connectTCP(host: host, port: String(url.port ?? 80)) else { return refuse() }
        upstream = connected
        var path = url.percentEncodedPath.isEmpty ? "/" : url.percentEncodedPath
        if let query = url.percentEncodedQuery { path += "?" + query }
        lines[0] = "\(parts[0]) \(path) \(parts[2])"
        lines.removeAll { $0.lowercased().hasPrefix("proxy-") }
        writeAll(upstream, Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8))
        writeAll(upstream, request.rest)
    }
    defer { close(upstream) }
    relay(client, upstream)
}

/// Читает ровно `count` байт.
func readExactly(_ descriptor: Int32, _ count: Int) -> [UInt8]? {
    var bytes = [UInt8](repeating: 0, count: count)
    var offset = 0
    while offset < count {
        let received = bytes.withUnsafeMutableBytes { read(descriptor, $0.baseAddress! + offset, count - offset) }
        if received <= 0 { return nil }
        offset += received
    }
    return bytes
}

/// SOCKS5 (RFC 1928) с проверкой имени и пароля (RFC 1929).
func serveSocksClient(_ client: Int32, _ proxy: Control.Proxy) {
    defer { close(client) }
    var entry = ConnectionEntry(proxy: "socks5", clientPort: port(of: client, peer: true), outcome: "refused")
    var recorded = false
    defer { if !recorded { record(entry) } }
    func reply(_ bytes: [UInt8]) { writeAll(client, Data(bytes)) }

    guard let greeting = readExactly(client, 2), greeting[0] == 5, let methods = readExactly(client, Int(greeting[1])) else { return }
    if let required = proxy.username {
        guard methods.contains(2) else { return reply([5, 0xFF]) }
        reply([5, 2])
        guard let head = readExactly(client, 2), let name = readExactly(client, Int(head[1])),
            let length = readExactly(client, 1), let password = readExactly(client, Int(length[0]))
        else { return }
        entry.username = String(decoding: name, as: UTF8.self)
        entry.password = String(decoding: password, as: UTF8.self)
        guard entry.username == required, entry.password == proxy.password else { return reply([1, 1]) }
        reply([1, 0])
    } else {
        guard methods.contains(0) else { return reply([5, 0xFF]) }
        reply([5, 0])
    }

    guard let request = readExactly(client, 4), request[0] == 5, request[1] == 1 else { return }
    let host: String
    switch request[3] {
    case 1:
        guard let bytes = readExactly(client, 4) else { return }
        host = bytes.map(String.init).joined(separator: ".")
        entry.targetKind = "ipv4"
    case 3:
        guard let length = readExactly(client, 1), let bytes = readExactly(client, Int(length[0])) else { return }
        host = String(decoding: bytes, as: UTF8.self)
        entry.targetKind = "name"
    case 4:
        guard let bytes = readExactly(client, 16) else { return }
        var address = in6_addr()
        withUnsafeMutableBytes(of: &address) { $0.copyBytes(from: bytes) }
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        inet_ntop(AF_INET6, &address, &text, socklen_t(text.count))
        host = text.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        entry.targetKind = "ipv6"
    default:
        return
    }
    guard let portBytes = readExactly(client, 2) else { return }
    let targetPort = UInt16(portBytes[0]) << 8 | UInt16(portBytes[1])
    entry.target = host
    entry.targetPort = targetPort
    if proxy.closeAfterReply == true {
        entry.outcome = "closed"
        return sendParts((proxy.replyParts ?? []).map(bytes(hex:)), to: client)
    }
    entry.outcome = "unreachable"
    guard let upstream = connectTCP(host: proxy.forwardTo ?? host, port: String(targetPort)) else { return reply([5, 5, 0, 1, 0, 0, 0, 0, 0, 0]) }
    defer { close(upstream) }
    entry.outgoingPort = port(of: upstream, peer: false)
    entry.outcome = "connected"
    record(entry)
    recorded = true
    if let parts = proxy.replyParts {
        sendParts(parts.map(bytes(hex:)), to: client)
    } else {
        reply([5, 0, 0, 1, 0, 0, 0, 0, 0, 0])
    }
    relay(client, upstream)
}

/// Прокси для проверки соединения: требует имя и пароль, молчит либо закрыт — по указанию теста.
func startProxy(_ proxy: Control.Proxy) {
    if proxy.closed == true { return }
    startListener(on: proxy.address) { client in
        if proxy.silent == true {
            // Соединение принято и остаётся открытым без единого байта в ответ.
            let clientPort = port(of: client, peer: true)
            record(ConnectionEntry(proxy: proxy.kind, clientPort: clientPort, outcome: "silent"))
            // Когда клиент закрывает соединение, это записывается отдельно: тест
            // видит фактическое закрытие, а не только запрос отмены.
            // Прерванное сигналом чтение повторяется: это не закрытие. Закрытие —
            // конец потока либо сброс соединения клиентом; иная ошибка им не считается.
            var byte: UInt8 = 0
            var count = read(client, &byte, 1)
            while count > 0 || (count < 0 && errno == EINTR) { count = read(client, &byte, 1) }
            if count == 0 || errno == ECONNRESET { recordClosure(clientPort) }
            close(client)
            return
        }
        if proxy.kind == "socks5" { serveSocksClient(client, proxy) } else { serveProxyClient(client, proxy) }
    }
}

func startHTTPProxy(on address: String) {
    startListener(on: address) { serveProxyClient($0) }
}

func startListener(on address: String, _ serve: @escaping @Sendable (Int32) -> Void) {
    let target = splitHostPort(address, defaultPort: "0")
    var hints = addrinfo()
    hints.ai_socktype = SOCK_STREAM
    hints.ai_flags = AI_NUMERICHOST | AI_PASSIVE
    var list: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(target.host, target.port, &hints, &list) == 0, let info = list else { exit(70) }
    defer { freeaddrinfo(list) }
    let listener = socket(info.pointee.ai_family, SOCK_STREAM, 0)
    var enabled: Int32 = 1
    setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &enabled, socklen_t(MemoryLayout<Int32>.size))
    guard listener >= 0, bind(listener, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0, listen(listener, 16) == 0 else {
        // Как и wireproxy, заглушка завершается, если адрес занят.
        FileHandle.standardError.write(Data("fake-wireproxy: cannot listen on \(address)\n".utf8))
        exit(1)
    }
    Thread {
        while true {
            let client = accept(listener, nil, nil)
            if client < 0 { continue }
            Thread { serve(client) }.start()
        }
    }.start()
}

// MARK: - Запуск

signal(SIGPIPE, SIG_IGN)

let arguments = Array(CommandLine.arguments.dropFirst())
let checkMode = arguments.contains("-n")
let configPath = arguments.firstIndex(of: "-c").flatMap { index in
    arguments.indices.contains(index + 1) ? arguments[index + 1] : nil
}
let input = configPath.flatMap { FileHandle(forReadingAtPath: $0)?.readDataToEndOfFile() } ?? Data()
let control = (try? Data(contentsOf: controlURL)).flatMap { try? JSONDecoder().decode(Control.self, from: $0) }

/// Источник событий SIGINT: корректная остановка, как у эталонной сборки.
/// Возвращается, когда ядро уже учитывает сигналы для него: сигнал,
/// отправленный после появления записи в журнале, не теряется.
func armedInterruptSource(exitCode: Int32) -> any DispatchSourceSignal {
    signal(SIGINT, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: DispatchQueue(label: "fake-wireproxy.interrupt"))
    let armed = DispatchSemaphore(value: 0)
    source.setEventHandler { exit(exitCode) }
    source.setRegistrationHandler { armed.signal() }
    source.resume()
    armed.wait()
    return source
}

/// Источник событий SIGINT живёт до конца работы заглушки.
var interruptSource: (any DispatchSourceSignal)?

// Обработка SIGINT готова до записи в журнал: тест отправляет сигнал, как
// только видит запись. Перед `exec` сигнал не трогается: игнорирование
// унаследовала бы новая программа.
if !checkMode, control?.run?.execPath == nil {
    if control?.run?.ignoreInterrupt == true {
        signal(SIGINT, SIG_IGN)
    } else {
        interruptSource = armedInterruptSource(exitCode: control?.run?.exitCode ?? 0)
    }
}

appendToJournal(
    JournalEntry(
        time: Date().timeIntervalSince1970,
        pid: getpid(),
        mode: checkMode ? "check" : "run",
        arguments: arguments,
        environment: launchEnvironment(),
        inputSHA256: SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined(),
        inputBytes: input.count
    ))

if checkMode {
    let check = control?.check
    if let path = check?.writeFilePath, let content = check?.writeFileContent {
        let descriptor = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        if descriptor >= 0 {
            writeAll(descriptor, Data(content.utf8))
            close(descriptor)
        }
    }
    if let path = check?.relinkPath, let target = check?.relinkTarget {
        unlink(path)
        symlink(target, path)
    }
    writeAll(STDOUT_FILENO, Data((check?.output ?? "Config OK\n").utf8))
    if let volume = check?.outputBytes, volume > 0 {
        let line = Data((String(repeating: "x", count: 1023) + "\n").utf8)
        var remaining = volume
        while remaining > 0 {
            writeAll(STDOUT_FILENO, line.prefix(remaining))
            remaining -= min(remaining, line.count)
        }
    }
    if check?.hang == true { sleepForever() }
    exit(check?.exitCode ?? 0)
}

let run = control?.run
let exitCode = run?.exitCode ?? 0

for line in run?.stderrLines ?? [] {
    writeAll(STDERR_FILENO, Data((line + "\n").utf8))
}

if let path = run?.execPath {
    let values = [path] + (run?.execArguments ?? [])
    var pointers: [UnsafeMutablePointer<CChar>?] = values.map { strdup($0) }
    pointers.append(nil)
    execv(path, pointers)
    exit(71)
}

if let address = run?.httpProxy {
    startHTTPProxy(on: address)
}
for proxy in run?.proxies ?? [] {
    startProxy(proxy)
}
if let writes = run?.writes {
    Thread.detachNewThread { performWrites(writes) }
}
// Память заполняется, чтобы страницы вошли в physical footprint, и удерживается до конца.
nonisolated(unsafe) var heldMemory: UnsafeMutableRawPointer?
if let bytes = run?.holdBytes, bytes > 0 {
    heldMemory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16)
    memset(heldMemory, 0x5A, bytes)
}
if let share = run?.cpuShare, share > 0 {
    Thread.detachNewThread { burn(share: min(share, 1)) }
}

if let delay = run?.exitAfterMilliseconds {
    usleep(UInt32(max(0, delay)) * 1000)
    if let number = run?.raiseSignal {
        signal(number, SIG_DFL)
        raise(number)
    }
    exit(exitCode)
}

if let number = run?.raiseSignal {
    signal(number, SIG_DFL)
    raise(number)
}

// Главная очередь обслуживает обработчик SIGINT.
dispatchMain()
