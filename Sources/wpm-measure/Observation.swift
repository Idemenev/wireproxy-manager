import Darwin
import Foundation
import WireproxyCore
import WireproxySystem

/// Служебные подкоманды скриптов замеров (P1.7, P1.8).
///
///   wpm-measure identity --pid <PID>
///       экземпляр процесса: версия PID и время старта; по ним сверяется
///       экземпляр до и после наблюдения;
///   wpm-measure instance --app-directory <каталог>
///       управляемый wireproxy по записи экземпляра — только подтверждённый;
///   wpm-measure ip <текст>
///       нормальная форма IP-адреса по системному разбору либо `invalid`;
///   wpm-measure clock
///       пара отметок: монотонная (та же шкала, что у остальных отметок
///       утилиты) и настенная, наносекунды;
///   wpm-measure network-verdict --directory <каталог> --pid <PID> --seconds <N> --samples <S>
///       вердикт по сохранённому наблюдению `watch-network.sh`.
package enum Observation {
    static let usage = """
        wpm-measure identity --pid <PID>
               wpm-measure instance --app-directory <directory>
               wpm-measure ip <text>
               wpm-measure clock
               wpm-measure network-verdict --directory <directory> --pid <PID> --seconds <seconds> --samples <samples>
        """

    /// `instance`: управляемый wireproxy по записи экземпляра каталога
    /// приложения. PID печатается, только если принадлежность подтверждена
    /// тем же способом, что у приложения, до и после чтения (R-08); иначе —
    /// `instance=unconfirmed`, `instance=none` — записи нет.
    static func instance(_ arguments: [String]) -> Int32? {
        guard let directory = value(of: "--app-directory", in: arguments).map({ URL(fileURLWithPath: $0) }) else { return nil }
        var status = stat()
        if lstat(directory.appendingPathComponent("instance.json").path, &status) != 0, errno == ENOENT {
            print("instance=none")
            return 2
        }
        guard case .success(let opened) = InstanceAccess.open(directory) else {
            print("instance=unconfirmed reason=the instance record cannot be read safely")
            return 2
        }
        defer { close(opened.directory) }
        let verifier = OwnershipVerifier(inspector: SystemProcessInspector(), currentUserID: getuid())
        guard case .own(let owned) = verifier.check(opened.record), case .own(let after) = verifier.check(opened.record),
            after.token == owned.token
        else {
            print("instance=unconfirmed reason=ownership is not confirmed")
            return 2
        }
        print("instance=confirmed pid=\(owned.token.pid) pid_version=\(owned.token.pidVersion)")
        return 0
    }

    /// Нормальная форма IP-адреса по системному разбору (`inet_pton`,
    /// `inet_ntop`); `nil` — не адрес IPv4 и не IPv6. IPv4-mapped IPv6
    /// (`::ffff:a.b.c.d`) — тот же адрес IPv4.
    package static func normalizedAddress(_ text: String) -> String? {
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 { return ipv4(&v4) }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, text, &v6) == 1 {
            let bytes = withUnsafeBytes(of: v6) { Array($0) }
            if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
                withUnsafeMutableBytes(of: &v4) { $0.copyBytes(from: bytes[12..<16]) }
                return ipv4(&v4)
            }
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &v6, &buffer, socklen_t(buffer.count)) != nil else { return nil }
            return cString(buffer)
        }
        return nil
    }

    private static func ipv4(_ address: inout in_addr) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &address, &buffer, socklen_t(buffer.count)) != nil else { return nil }
        return cString(buffer)
    }

    /// Строка C из буфера — до завершающего нуля.
    static func cString(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// `ip`: нормальная форма адреса либо `invalid` с кодом 2.
    static func ip(_ arguments: [String]) -> Int32? {
        guard arguments.count == 2 else { return nil }
        guard let address = normalizedAddress(arguments[1]) else {
            print("invalid")
            return 2
        }
        print(address)
        return 0
    }

    static func identity(_ arguments: [String]) -> Int32? {
        guard let pid = value(of: "--pid", in: arguments).flatMap({ Int32($0) }), pid > 0 else { return nil }
        guard let found = ProcessWatch.identity(pid: pid) else {
            print("result=gone")
            return 2
        }
        print("pid=\(pid) pid_version=\(found.token.pidVersion) start=\(found.start.seconds).\(String(format: "%06d", found.start.microseconds))")
        return 0
    }

    /// `stamp`: каждая строка ввода — с монотонной отметкой поступления,
    /// наносекунды: «отметка строка». Отметка берётся при чтении, в котором
    /// пришёл конец строки. Строка без перевода строки в конце ввода выводится
    /// тоже без него: разбор её отвергнет.
    static func stamp() -> Int32 {
        var pending: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 65_536)
        func put(_ bytes: [UInt8]) -> Bool {
            var offset = 0
            while offset < bytes.count {
                let written = bytes[offset...].withUnsafeBytes { write(1, $0.baseAddress, $0.count) }
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
        while true {
            let count = read(0, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { return 1 }
            let now = Array("\(ProcessWatch.now()) ".utf8)
            guard count > 0 else {
                return pending.isEmpty || put(now + pending) ? 0 : 1
            }
            pending += buffer[0..<count]
            var output: [UInt8] = []
            while let newline = pending.firstIndex(of: 10) {
                output += now + pending[...newline]
                pending.removeSubrange(...newline)
            }
            guard put(output) else { return 1 }
        }
    }

    static func clock() -> Int32 {
        print("\(ProcessWatch.now()) \(clock_gettime_nsec_np(CLOCK_REALTIME))")
        return 0
    }

    /// Каталог наблюдения: `all.csv`, `loopback.csv`, `external.csv`, для каждого
    /// `<имя>.status` — «код начало конец», `identity-before.txt`, `identity-after.txt`.
    static func networkVerdict(_ arguments: [String]) -> Int32? {
        guard let directory = value(of: "--directory", in: arguments).map({ URL(fileURLWithPath: $0) }),
            let pid = value(of: "--pid", in: arguments).flatMap({ Int32($0) }),
            let seconds = value(of: "--seconds", in: arguments).flatMap({ Int($0) }), seconds > 0,
            let samples = value(of: "--samples", in: arguments).flatMap({ Int($0) }), samples > seconds
        else { return nil }
        func text(_ name: String) -> String {
            (try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        func collector(_ name: String) -> NetworkVerdict.Collector {
            let status = text("\(name).status").split(whereSeparator: \.isWhitespace)
            // Без файла состояния сборщик считается не отработавшим.
            guard status.count == 3, let code = Int32(status[0]), let start = UInt64(status[1]), let end = UInt64(status[2]) else {
                return NetworkVerdict.Collector(text: text("\(name).csv"), exitCode: -1)
            }
            return NetworkVerdict.Collector(text: text("\(name).csv"), exitCode: code, startedAt: start, endedAt: end)
        }
        let input = NetworkVerdict.Input(
            all: collector("all"), loopback: collector("loopback"), external: collector("external"), pid: pid, seconds: seconds,
            samples: samples, identityBefore: text("identity-before.txt").trimmingCharacters(in: .whitespacesAndNewlines),
            identityAfter: text("identity-after.txt").trimmingCharacters(in: .whitespacesAndNewlines))
        let (verdict, details) = NetworkVerdict.evaluateWithDetails(input)
        for line in details { print(line) }
        switch verdict {
        case .pass:
            print("all traffic of the application is on loopback")
            print("verdict=PASS")
            return 0
        case .fail(let reason):
            print(reason)
            print("verdict=FAIL")
            return 1
        case .notCounted(let reason):
            print("measurement NOT COUNTED: \(reason)")
            print("verdict=NOT_COUNTED")
            return 2
        }
    }
}
