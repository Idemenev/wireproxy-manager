import Foundation
import WireproxyCore

/// Сведения о процессах средствами macOS (R-08). Привилегии и entitlements не
/// нужны: используются порт имени задачи и сведения, доступные владельцу процесса.
public struct SystemProcessInspector: ProcessInspector {
    /// Состояние процесса «завершён, но не убран родителем».
    private static let zombieStatus: UInt32 = 5

    public init() {}

    public func token(forPID pid: Int32) -> Result<ProcessToken, ProcessLookupFailure> {
        // Сначала определённый ответ системы: процесса нет либо он чужой.
        if case .failure(let failure) = Self.basicInfo(pid) { return .failure(failure) }

        var name: mach_port_name_t = 0
        let status = task_name_for_pid(mach_task_self_, pid, &name)
        guard status == KERN_SUCCESS else {
            // Процесс мог завершиться между двумя вызовами.
            if case .failure(let failure) = Self.basicInfo(pid) { return .failure(failure) }
            return .failure(.unavailable(systemErrorCode: status))
        }
        defer { mach_port_deallocate(mach_task_self_, name) }

        var token = audit_token_t()
        var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)
        let infoStatus = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(name, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        guard infoStatus == KERN_SUCCESS else { return .failure(.unavailable(systemErrorCode: infoStatus)) }

        let words = withUnsafeBytes(of: token.val) { Array($0.bindMemory(to: UInt32.self)) }
        // Слова 5 и 7 токена — PID и версия PID.
        guard words.count == 8, Int32(bitPattern: words[5]) == pid else {
            return .failure(.unavailable(systemErrorCode: nil))
        }
        return .success(ProcessToken(pid: pid, pidVersion: Int32(bitPattern: words[7]), words: words))
    }

    public func traits(forPID pid: Int32) -> Result<ProcessTraits, ProcessLookupFailure> {
        let info: proc_bsdinfo
        switch Self.basicInfo(pid) {
        case .success(let value): info = value
        case .failure(let failure): return .failure(failure)
        }
        guard let path = Self.executablePath(ofPID: pid), let environment = Self.environment(pid) else {
            if case .failure(let failure) = Self.basicInfo(pid) { return .failure(failure) }
            return .failure(.unavailable(systemErrorCode: nil))
        }
        return .success(
            ProcessTraits(
                environment: environment,
                executablePath: path,
                userID: info.pbi_uid,
                startTime: ProcessStartTime(seconds: Int64(info.pbi_start_tvsec), microseconds: Int32(info.pbi_start_tvusec))
            ))
    }

    public func processIDs(executablePath: String) -> Result<[Int32], ProcessLookupFailure> {
        switch Self.allProcessIDs() {
        case .success(let pids): Self.candidates(among: pids, executablePath: executablePath)
        case .failure(let failure): .failure(failure)
        }
    }

    /// Полный список PID системы либо «сведения недоступны», если полнота
    /// списка не подтверждена. Системный вызов передаётся параметром, чтобы
    /// тесты могли проверить поведение при неполном списке.
    public static func allProcessIDs(
        list: (UnsafeMutableRawPointer?, Int32) -> Int32 = { proc_listallpids($0, $1) }
    ) -> Result<[Int32], ProcessLookupFailure> {
        var capacity = Int(list(nil, 0))
        for _ in 0..<3 {
            guard capacity > 0 else { return .failure(.unavailable(systemErrorCode: errno)) }
            var pids = [Int32](repeating: 0, count: capacity + 64)
            let count = Int(pids.withUnsafeMutableBytes { list($0.baseAddress, Int32($0.count)) })
            guard count > 0 else { return .failure(.unavailable(systemErrorCode: errno)) }
            // Буфер, заполненный до конца, не подтверждает, что в него вошли все
            // процессы: чтение повторяется с большим буфером.
            if count < pids.count { return .success(Array(pids.prefix(count))) }
            capacity = pids.count * 2
        }
        return .failure(.unavailable(systemErrorCode: nil))
    }

    /// Процессы текущего пользователя из списка, запущенные из этого файла.
    /// Кандидат пропускается, только если система подтвердила, что процесса
    /// нет либо он чужой. Если сведения о процессе или путь его файла получить
    /// не удалось, поиск неполон: итог — «сведения недоступны» (R-08).
    /// Источники сведений передаются параметрами, чтобы тесты могли проверить
    /// поведение при отказах системы.
    public static func candidates(
        among pids: [Int32], executablePath: String,
        lookup: (Int32) -> ProcessLookupFailure? = { SystemProcessInspector.lookupFailure(forPID: $0) },
        path: (Int32) -> String? = { SystemProcessInspector.executablePath(ofPID: $0) }
    ) -> Result<[Int32], ProcessLookupFailure> {
        var matching: [Int32] = []
        for pid in pids where pid > 0 {
            switch lookup(pid) {
            case .none: break
            case .noSuchProcess?, .otherUser?: continue
            case .unavailable(let code)?: return .failure(.unavailable(systemErrorCode: code))
            }
            guard let processPath = path(pid) else {
                // Процесс мог завершиться между двумя вызовами.
                switch lookup(pid) {
                case .noSuchProcess?, .otherUser?: continue
                case .none: return .failure(.unavailable(systemErrorCode: nil))
                case .unavailable(let code)?: return .failure(.unavailable(systemErrorCode: code))
                }
            }
            if processPath == executablePath { matching.append(pid) }
        }
        return .success(matching)
    }

    /// Почему процесс не считается работающим процессом текущего пользователя;
    /// `nil`, если такой процесс есть.
    public static func lookupFailure(forPID pid: Int32) -> ProcessLookupFailure? {
        if case .failure(let failure) = basicInfo(pid) { failure } else { nil }
    }

    public func bootSessionUUID() -> String? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        let text = String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        return text.isEmpty ? nil : text
    }

    /// Канонический путь файла: тот же вид, в каком система сообщает путь
    /// исполняемого файла процесса. `nil`, если файла нет.
    public static func canonicalPath(of path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Основные сведения о процессе текущего пользователя. «Нет такого
    /// процесса» и «процесс другого пользователя» — определённые ответы
    /// системы; любая другая ошибка — «сведения недоступны».
    private static func basicInfo(_ pid: Int32) -> Result<proc_bsdinfo, ProcessLookupFailure> {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        errno = 0
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else {
            switch errno {
            case ESRCH: return .failure(.noSuchProcess)
            case EPERM: return .failure(.otherUser)
            default: return .failure(.unavailable(systemErrorCode: errno))
            }
        }
        if info.pbi_status == zombieStatus { return .failure(.noSuchProcess) }
        if info.pbi_uid != getuid() { return .failure(.otherUser) }
        return .success(info)
    }

    /// Канонический путь исполняемого файла процесса; `nil`, если система его не дала.
    public static func executablePath(ofPID pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    /// Аргументы, с которыми процесс создан, через `KERN_PROCARGS2`; первый —
    /// имя программы. `nil` — система их не дала.
    public static func launchArguments(ofPID pid: Int32) -> [String]? {
        processArguments(pid)?.arguments ?? nil
    }

    /// Окружение, с которым процесс создан, через `KERN_PROCARGS2`.
    private static func environment(_ pid: Int32) -> [String: String]? {
        processArguments(pid)?.environment
    }

    /// Аргументы и окружение процесса из `KERN_PROCARGS2`; аргументы — `nil`,
    /// если их меньше, чем объявлено. Окружение разбирается как прежде.
    private static func processArguments(_ pid: Int32) -> (arguments: [String]?, environment: [String: String])? {
        var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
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
        var arguments: [String]? = []
        for _ in 0..<max(0, argumentCount) {
            guard index < size else {
                arguments = nil
                break
            }
            arguments?.append(nextString())
        }
        var result: [String: String] = [:]
        while index < size {
            let entry = nextString()
            if entry.isEmpty { break }
            guard let separator = entry.firstIndex(of: "=") else { continue }
            result[String(entry[..<separator])] = String(entry[entry.index(after: separator)...])
        }
        return (arguments, result)
    }
}
