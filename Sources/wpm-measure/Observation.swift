import Darwin
import Foundation

/// Служебные подкоманды скриптов замеров (P1.7, P1.8).
///
///   wpm-measure identity --pid <PID>
///       экземпляр процесса: версия PID и время старта; по ним сверяется
///       экземпляр до и после наблюдения;
///   wpm-measure clock
///       пара отметок: монотонная (та же шкала, что у остальных отметок
///       утилиты) и настенная, наносекунды;
///   wpm-measure network-verdict --directory <каталог> --pid <PID> --seconds <N> --samples <S>
///       вердикт по сохранённому наблюдению `watch-network.sh`.
package enum Observation {
    static let usage = """
        wpm-measure identity --pid <PID>
               wpm-measure clock
               wpm-measure network-verdict --directory <directory> --pid <PID> --seconds <seconds> --samples <samples>
        """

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
