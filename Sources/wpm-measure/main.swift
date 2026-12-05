// wpm-measure — измерения по методике R-17.
//
//   wpm-measure sample --pid <PID> --duration <секунды> [--build-id <идентификатор>]
//
// Раз в секунду читает процессорное время и physical footprint процесса и
// печатает в stdout ежесекундные значения и итог: среднюю загрузку CPU,
// максимум памяти по замерам и по счётчику ядра, всплески активности.
// На диск утилита не пишет: результат сохраняет вызывающий скрипт.
//
//   wpm-measure icon --pid <PID> [--wait <описание> [--timeout <секунды>]]
//
// Читает описание значка приложения в строке меню для средств доступности и
// ждёт заданного состояния (R-12); см. IconWatch.swift.
//
//   wpm-measure records [--app-directory <каталог>]
//
// Сверяет записи приложения в логах с каталогом сообщений и аргументы
// управляемого процесса, не печатая их содержимое; см. ManagerRecords.swift.
//
//   wpm-measure suspend …
//
// Приостанавливает управляемый wireproxy на время замера только по
// подтверждённой записи экземпляра и audit token; см. Suspension.swift.
//
//   wpm-measure ready <путь к .app> [--runs <число>]
//
// Готовность после запуска (SC-008): время от старта процесса до значка; см.
// ReadyTimer.swift.
//
//   wpm-measure watch [--heap-pid <PID>] [--heap-interval <секунды>]
//
// События файловой системы и состав памяти в контрольном прогоне отсутствия
// телеметрии (SC-023); см. Watch.swift.

import Foundation

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data("wpm-measure: \(message)\n".utf8))
    exit(code)
}

func value(of option: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: option), arguments.indices.contains(index + 1) else { return nil }
    return arguments[index + 1]
}

let usage = "usage: wpm-measure sample --pid <PID> --duration <seconds> [--build-id <id>]\n       \(IconWatch.usage)\n       \(Suspension.usage)\n       \(Observation.usage)\n       \(ResultWatch.usage)\n       \(ReadyTimer.usage)\n       \(Watch.usage)"
let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "icon" {
    guard let code = IconWatch.run(arguments) else { fail(usage, code: 64) }
    exit(code)
}
if arguments.first == "records" {
    guard let code = ManagerRecords.run(arguments) else { fail(usage, code: 64) }
    exit(code)
}
if arguments.first == "suspend" {
    guard let code = Suspension.run(arguments) else { fail(usage, code: 64) }
    exit(code)
}
// Сторож приостановки; обычно его запускает подкоманда `suspend`.
if arguments.first == "keeper" {
    guard let code = Keeper.run(arguments) else { fail(usage, code: 64) }
    exit(code)
}
switch arguments.first {
case "identity":
    guard let code = Observation.identity(arguments) else { fail(usage, code: 64) }
    exit(code)
case "instance":
    guard let code = Observation.instance(arguments) else { fail(usage, code: 64) }
    exit(code)
case "ip":
    guard let code = Observation.ip(arguments) else { fail(usage, code: 64) }
    exit(code)
case "clock":
    exit(Observation.clock())
case "stamp":
    exit(Observation.stamp())
case "network-verdict":
    guard let code = Observation.networkVerdict(arguments) else { fail(usage, code: 64) }
    exit(code)
case "observe":
    guard let code = ResultWatch.run(arguments) else { fail(usage, code: 64) }
    exit(code)
case "ready":
    guard let code = ReadyTimer.run(arguments) else { fail(usage, code: 64) }
    exit(code)
case "watch":
    guard let code = Watch.run(arguments) else { fail(usage, code: 64) }
    exit(code)
default:
    break
}
guard arguments.first == "sample" else { fail(usage, code: 64) }
guard
    let pid = value(of: "--pid", in: arguments).flatMap({ Int32($0) }), pid > 0,
    let duration = value(of: "--duration", in: arguments).flatMap({ Int($0) }), duration > 0
else { fail(usage, code: 64) }
let buildID = value(of: "--build-id", in: arguments) ?? "unknown"

guard var previous = Sampler.sample(pid: pid) else { fail("cannot read process \(pid)", code: 2) }
let first = previous

print("model=\(Sampler.machineModel())")
print("system=\(Sampler.systemVersion())")
print("build=\(buildID)")
print("pid=\(pid)")
print("duration_s=\(duration)")
print("second,cpu_delta_ns,footprint_bytes")

let start = DispatchTime.now().uptimeNanoseconds
var deltas: [UInt64] = []
var sampledMaximum = first.physicalFootprintBytes
for second in 1...duration {
    // Замеры привязаны к началу прогона, чтобы шаг не накапливал сдвиг.
    let deadline = start + UInt64(second) * 1_000_000_000
    let now = DispatchTime.now().uptimeNanoseconds
    if deadline > now {
        var interval = timespec(tv_sec: Int((deadline - now) / 1_000_000_000), tv_nsec: Int((deadline - now) % 1_000_000_000))
        nanosleep(&interval, nil)
    }
    guard let current = Sampler.sample(pid: pid) else { fail("process \(pid) is gone after \(second - 1) s", code: 2) }
    let delta = current.cpuTimeNanoseconds >= previous.cpuTimeNanoseconds
        ? current.cpuTimeNanoseconds - previous.cpuTimeNanoseconds : 0
    deltas.append(delta)
    sampledMaximum = max(sampledMaximum, current.physicalFootprintBytes)
    print("\(second),\(delta),\(current.physicalFootprintBytes)")
    previous = current
}

let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
let cpuPercent = Double(previous.cpuTimeNanoseconds - first.cpuTimeNanoseconds) / 1_000_000_000 / elapsed * 100
let bursts = BurstDetection.bursts(inCPUDeltas: deltas)
let intervals = BurstDetection.startIntervals(of: bursts)

print(String(format: "cpu_average_percent=%.3f", cpuPercent))
print("footprint_max_sampled_bytes=\(sampledMaximum)")
print("footprint_lifetime_max_bytes=\(previous.lifetimeMaxFootprintBytes)")
print("burst_threshold_ns=\(BurstDetection.defaultThresholdNanoseconds)")
print("bursts=\(bursts.count)")
print("burst_starts_s=\(bursts.map { String($0.startSecond) }.joined(separator: " "))")
print("burst_min_interval_s=\(intervals.min().map(String.init) ?? "none")")
