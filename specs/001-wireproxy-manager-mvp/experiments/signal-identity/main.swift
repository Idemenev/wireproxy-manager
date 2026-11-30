// sigtool — минимальная экспериментальная программа. Не является частью
// Wireproxy Manager.
//
// Проверяет, можно ли без особых прав получить audit token процесса того же
// пользователя, отправить сигнал именно этому экземпляру процесса
// (proc_signal_with_audittoken) и прочитать его окружение.

import Foundation
import Darwin

setvbuf(stdout, nil, _IOLBF, 0)

func values(_ t: audit_token_t) -> [UInt32] {
    [t.val.0, t.val.1, t.val.2, t.val.3, t.val.4, t.val.5, t.val.6, t.val.7]
}

func token(from v: [UInt32]) -> audit_token_t {
    audit_token_t(val: (v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7]))
}

/// Audit token процесса через порт имени задачи; права на управление задачей не нужны.
func auditToken(of pid: pid_t) -> (audit_token_t?, String) {
    var name: mach_port_name_t = 0
    let kr = task_name_for_pid(mach_task_self_, pid, &name)
    guard kr == KERN_SUCCESS else { return (nil, "task_name_for_pid failed: \(kr)") }
    defer { mach_port_deallocate(mach_task_self_, name) }
    var t = audit_token_t()
    var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)
    let kr2 = withUnsafeMutablePointer(to: &t) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(name, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
        }
    }
    guard kr2 == KERN_SUCCESS else { return (nil, "task_info(TASK_AUDIT_TOKEN) failed: \(kr2)") }
    return (t, "ok")
}

func signal(_ t: audit_token_t, _ sig: Int32) -> String {
    var copy = t
    let r = proc_signal_with_audittoken(&copy, sig)
    return r == 0 ? "delivered" : "refused: \(String(cString: strerror(r))) (\(r))"
}

/// Значение переменной окружения другого процесса через sysctl KERN_PROCARGS2.
func environmentValue(of pid: pid_t, _ key: String) -> (String?, String) {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { return (nil, "sysctl failed: \(String(cString: strerror(errno)))") }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return (nil, "sysctl failed: \(String(cString: strerror(errno)))") }
    let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
    var i = 4
    while i < size, buffer[i] != 0 { i += 1 }          // путь исполняемого файла
    while i < size, buffer[i] == 0 { i += 1 }
    var strings: [String] = []
    while i < size {
        var j = i
        while j < size, buffer[j] != 0 { j += 1 }
        if j == i { break }
        strings.append(String(decoding: buffer[i..<j], as: UTF8.self))
        i = j + 1
    }
    for entry in strings.dropFirst(Int(argc)) where entry.hasPrefix(key + "=") {
        return (String(entry.dropFirst(key.count + 1)), "ok")
    }
    return (nil, "variable not found among \(max(strings.count - Int(argc), 0)) environment entries")
}

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "child":
    // Дочерний процесс, запущенный через Foundation.Process.
    let marker = UUID().uuidString
    let p = Process()
    p.executableURL = URL(fileURLWithPath: args[2])
    p.arguments = ["-mode", "steady", "-n", "0", "-interval", "50ms"]
    p.environment = ["WPM_TOKEN": marker]
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    usleep(200_000)
    let pid = p.processIdentifier
    let (t, how) = auditToken(of: pid)
    guard let t else { print("child \(pid): \(how)"); p.terminate(); exit(1) }
    let v = values(t)
    print("child \(pid): token obtained, pid in token \(v[5]), pid version \(v[7]), euid \(v[1])")
    let (again, _) = auditToken(of: pid)
    print("token read twice is identical: \(again.map { values($0) == v } ?? false)")
    let (env, envHow) = environmentValue(of: pid, "WPM_TOKEN")
    print("environment marker read back: \(env == marker ? "matches" : "does not match (\(envHow))")")
    var wrong = v; wrong[7] = v[7] &+ 1
    print("signal 2 with a wrong pid version: \(signal(token(from: wrong), SIGINT)); child still running: \(p.isRunning)")
    print("signal 2 with the right token: \(signal(t, SIGINT))")
    p.waitUntilExit()
    print("child ended: \(p.terminationReason == .exit ? "exit code" : "signal") \(p.terminationStatus)")
    print("signal 2 with the same token after the child ended: \(signal(t, SIGINT))")
case "token":
    let (t, how) = auditToken(of: pid_t(args[2])!)
    print(t.map { values($0).map(String.init).joined(separator: " ") } ?? "ERROR \(how)")
case "signal":
    let v = args[2..<10].map { UInt32($0)! }
    print(signal(token(from: Array(v)), Int32(args[10])!))
case "env":
    let (value, how) = environmentValue(of: pid_t(args[2])!, args[3])
    print(value ?? "ERROR \(how)")
case "scan":
    // Найти процессы текущего пользователя с заданным значением переменной окружения.
    let started = Date()
    var pids = [pid_t](repeating: 0, count: 8192)
    let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
    var found: [pid_t] = [], readable = 0
    for pid in pids.prefix(n) where pid > 0 {
        let (value, how) = environmentValue(of: pid, args[2])
        if how == "ok" || how.hasPrefix("variable") { readable += 1 }
        if value == args[3] { found.append(pid) }
    }
    print("processes \(n), environment readable for \(readable), matches \(found), "
        + "\(Int(Date().timeIntervalSince(started) * 1000)) ms")
case "candidates":
    // Сколько процессов текущего пользователя и у скольких из них нельзя
    // прочитать окружение или получить токен; сколько запущено из заданного файла.
    var pids = [pid_t](repeating: 0, count: 8192)
    let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
    var mine = 0, envUnreadable = 0, tokenUnavailable = 0, samePath = 0, gone = 0
    for pid in pids.prefix(n) where pid > 0 {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { gone += 1; continue }
        guard info.pbi_uid == getuid() else { continue }
        mine += 1
        let (_, how) = environmentValue(of: pid, "WPM_TOKEN")
        if !(how == "ok" || how.hasPrefix("variable")) { envUnreadable += 1 }
        if auditToken(of: pid).0 == nil { tokenUnavailable += 1 }
        var path = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &path, UInt32(path.count)) > 0, String(cString: path) == args[2] { samePath += 1 }
    }
    print("processes \(n); of the current user \(mine): environment unreadable \(envUnreadable), "
        + "token unavailable \(tokenUnavailable); started from the given file \(samePath); "
        + "basic information unavailable \(gone)")
default:
    print("usage: sigtool child|token|signal|env|scan|candidates")
}
