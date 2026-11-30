// Минимальная экспериментальная программа к замечанию M-05. Не является
// частью Wireproxy Manager. Проверяет источники измерений на собственных
// дочерних процессах.
// Запуск: gauge peak | gauge cpu <pid> <секунды> | gauge mem <pid> | gauge start <pid>
import Darwin
import Foundation

func usage(of pid: pid_t) -> rusage_info_v4? {
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    return result == 0 ? info : nil
}

var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
func seconds(_ ticks: UInt64) -> Double { Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1e9 }

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "peak":
    // Занять и освободить память между двумя чтениями: текущее значение
    // возвращается к исходному, а счётчик максимума за время жизни — нет.
    let megabyte = 1 << 20
    let before = usage(of: getpid())!
    let size = 200 * megabyte
    let block = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0)!
    memset(block, 1, size)
    let during = usage(of: getpid())!
    munmap(block, size)
    usleep(200_000)
    let after = usage(of: getpid())!
    print("  footprint before \(before.ri_phys_footprint / UInt64(megabyte)) MB,"
        + " while holding 200 MB \(during.ri_phys_footprint / UInt64(megabyte)) MB,"
        + " after release \(after.ri_phys_footprint / UInt64(megabyte)) MB")
    print("  lifetime maximum after release \(after.ri_lifetime_max_phys_footprint / UInt64(megabyte)) MB")
case "cpu":
    let pid = pid_t(args[2])!, span = Double(args[3])!
    let first = usage(of: pid)!, started = Date()
    Thread.sleep(forTimeInterval: span)
    let second = usage(of: pid)!, elapsed = Date().timeIntervalSince(started)
    let cpu = seconds(second.ri_user_time + second.ri_system_time) - seconds(first.ri_user_time + first.ri_system_time)
    print(String(format: "%.1f", cpu / elapsed * 100))
case "mem":
    print(usage(of: pid_t(args[2])!)!.ri_phys_footprint)
case "start":
    var info = proc_bsdinfo()
    proc_pidinfo(pid_t(args[2])!, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
    print(String(format: "%.3f", Date().timeIntervalSince1970 - Double(info.pbi_start_tvsec) - Double(info.pbi_start_tvusec) / 1e6))
default:
    print("usage: gauge peak | cpu <pid> <seconds> | mem <pid> | start <pid>")
}
