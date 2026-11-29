// sockparent — минимальная экспериментальная программа. Не является частью
// Wireproxy Manager.
//
// Запускает дочерний процесс через Foundation.Process, отдавая ему в stdout и
// stderr один конец безымянной пары датаграммных сокетов, и печатает, что
// получилось. Параметры — пары ключ=значение; всё после "--" уходит дочернему
// процессу.

import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

var opts: [String: String] = [:]
var childArgs: [String] = []
var afterDashes = false
for arg in CommandLine.arguments.dropFirst() {
    if afterDashes { childArgs.append(arg); continue }
    if arg == "--" { afterDashes = true; continue }
    let parts = arg.split(separator: "=", maxSplits: 1).map(String.init)
    opts[parts[0]] = parts.count > 1 ? parts[1] : "1"
}

let child = opts["child"] ?? ""
let mode = opts["mode"] ?? "read"            // read | noread | closepeer | crash
let sink = opts["sink"] ?? "dgram"           // dgram | pipe
let duration = Double(opts["duration"] ?? "0") ?? 0
let cycles = Int(opts["cycles"] ?? "1") ?? 1

func fdCount() -> Int {
    (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
}

func errnoName(_ e: Int32) -> String {
    switch e {
    case EAGAIN: return "EAGAIN"
    case ECONNRESET: return "ECONNRESET"
    case ENOTCONN: return "ENOTCONN"
    case ENOBUFS: return "ENOBUFS"
    default: return "errno \(e)"
    }
}

/// Читает все датаграммы, которые уже лежат в сокете, не блокируясь.
func drain(_ fd: Int32, into datagrams: inout [Data]) -> String {
    var buffer = [UInt8](repeating: 0, count: 262_144)
    while true {
        let n = recv(fd, &buffer, buffer.count, MSG_DONTWAIT)
        if n > 0 { datagrams.append(Data(buffer[0..<n])); continue }
        if n == 0 { return "0 bytes (end of stream)" }
        return errnoName(errno)
    }
}

func preview(_ d: Data) -> String {
    let text = String(decoding: d.prefix(70), as: UTF8.self)
        .replacingOccurrences(of: "\n", with: "\\n")
    return d.count > 70 ? "\(text)… (\(d.count) B)" : "\(text) (\(d.count) B)"
}

func runOnce(report: Bool) {
    var sv: [Int32] = [0, 0]
    var pipe: Pipe?
    let process = Process()
    process.executableURL = URL(fileURLWithPath: child)
    process.arguments = childArgs
    process.environment = ["REPORT": opts["report"] ?? ""]

    if sink == "dgram" {
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &sv) == 0 else { fatalError("socketpair") }
        if var snd = Int32(opts["sndbuf"] ?? "") {
            setsockopt(sv[1], SOL_SOCKET, SO_SNDBUF, &snd, socklen_t(MemoryLayout<Int32>.size))
        }
        if var rcv = Int32(opts["rcvbuf"] ?? "") {
            setsockopt(sv[0], SOL_SOCKET, SO_RCVBUF, &rcv, socklen_t(MemoryLayout<Int32>.size))
        }
        if opts["prefill"] != nil {
            // Заполнить приёмную очередь до отказа ещё до запуска дочернего процесса.
            let filler = [UInt8](repeating: 0x2E, count: 100)
            var queued = 0
            while send(sv[1], filler, filler.count, MSG_DONTWAIT) > 0 { queued += 1 }
            print("receive queue prefilled with \(queued) datagrams, then \(errnoName(errno))")
        }
        if opts["nonblock"] != nil {
            _ = fcntl(sv[1], F_SETFL, fcntl(sv[1], F_GETFL) | O_NONBLOCK)
        }
        let handle = FileHandle(fileDescriptor: sv[1], closeOnDealloc: false)
        process.standardOutput = handle
        process.standardError = handle
    } else {
        pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
    }

    var stdinPipe: Pipe?
    if let path = opts["stdin"] {
        stdinPipe = Pipe()
        process.standardInput = stdinPipe
        _ = path
    } else {
        process.standardInput = FileHandle.nullDevice
    }

    do { try process.run() } catch {
        print("launch error: \(error)")
        return
    }
    if sink == "dgram" { close(sv[1]) }   // у родителя остаётся только свой конец
    if let stdinPipe, let path = opts["stdin"] {
        stdinPipe.fileHandleForWriting.write(FileManager.default.contents(atPath: path) ?? Data())
        try? stdinPipe.fileHandleForWriting.close()
    }

    var datagrams: [Data] = []
    let started = Date()
    var interrupted = false
    var peerClosed = false

    func stopIfDue() {
        if duration > 0, !interrupted, Date().timeIntervalSince(started) >= duration {
            if opts["forcekill"] != nil {
                kill(process.processIdentifier, SIGKILL)   // принудительная остановка
            } else {
                process.interrupt()            // SIGINT, как при корректной остановке
            }
            interrupted = true
        }
    }

    switch mode {
    case "crash":
        while datagrams.isEmpty { _ = drain(sv[0], into: &datagrams); usleep(20_000) }
        print("CHILD_PID=\(process.processIdentifier)")
        fflush(stdout)
        kill(getpid(), SIGKILL)                // аварийное завершение родителя
    case "noread":
        while process.isRunning && Date().timeIntervalSince(started) < max(duration, 0) + 8 {
            stopIfDue(); usleep(20_000)
        }
    case "closepeer":
        while process.isRunning {
            if !peerClosed, Date().timeIntervalSince(started) >= 0.5 {
                close(sv[0]); peerClosed = true
            }
            stopIfDue(); usleep(20_000)
            if Date().timeIntervalSince(started) > duration + 8 { break }
        }
    default:
        while process.isRunning {
            if sink == "dgram" { _ = drain(sv[0], into: &datagrams) }
            stopIfDue(); usleep(10_000)
            if Date().timeIntervalSince(started) > duration + 8 { break }
        }
    }

    var blocked = false
    if process.isRunning {
        blocked = true
        kill(process.processIdentifier, SIGKILL)
    }
    process.waitUntilExit()

    var afterExit = "n/a"
    if sink == "dgram", !peerClosed {
        afterExit = drain(sv[0], into: &datagrams)
        close(sv[0])
    }
    if let pipe {
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        if !data.isEmpty { datagrams.append(data) }
    }

    guard report else { return }
    let reason = process.terminationReason == .exit ? "exit code" : "signal"
    print("child: \(blocked ? "DID NOT EXIT, killed by the experiment; " : "")\(reason) \(process.terminationStatus)")
    if mode != "closepeer" {
        let sizes = datagrams.map(\.count)
        print("received: \(datagrams.count) datagrams, sizes \(sizes.min() ?? 0)…\(sizes.max() ?? 0) B")
        for d in datagrams.prefix(Int(opts["show"] ?? "3") ?? 3) { print("  \(preview(d))") }
        print("recv after child exit returns: \(afterExit)")
    }
}

let before = fdCount()
for i in 1...cycles { runOnce(report: i == cycles) }
print("parent open descriptors: before \(before), after \(fdCount()) (\(cycles) launch\(cycles == 1 ? "" : "es"))")
