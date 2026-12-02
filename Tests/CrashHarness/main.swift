// CrashHarness — тестовая программа сбоев при запуске (contracts/process-launch.md,
// «Тестовая заглушка»; таблица R-08).
//
// Выполняет шаги 6 — 9 последовательности запуска настоящими адаптерами и
// аварийно завершается на заданном этапе, как приложение после сбоя.
// Запускает только указанную заглушку; туннеля не поднимает.
//
// Использование: CrashHarness <этап> <каталог приложения> <заглушка>
// Этапы: before-record, after-record, after-launch, after-running, after-exit.

import Foundation
import WireproxyCore
import WireproxySystem

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 3 else {
    fputs("usage: CrashHarness <stage> <application directory> <stub>\n", stderr)
    exit(64)
}
let stage = arguments[0]
let directory = AppDirectory(url: URL(fileURLWithPath: arguments[1], isDirectory: true))
guard let executable = SystemProcessInspector.canonicalPath(of: arguments[2]) else { exit(66) }

/// Аварийное завершение: ни обработчиков выхода, ни очистки.
func crash() -> Never {
    raise(SIGKILL)
    exit(70)
}

if stage == "before-record" { crash() }

// Шаг 6: запись намерения.
let store = InstanceRecordFileStore(directory: directory)
let inspector = SystemProcessInspector()
guard let session = inspector.bootSessionUUID() else { exit(71) }
let marker = UUID().uuidString
let record = InstanceRecord.launching(
    bootSessionUUID: session, launchMarker: marker, executablePath: executable,
    listeners: [.init(kind: .http, host: "127.0.0.1", port: 18088)],
    proxies: [.init(kind: .http, host: "127.0.0.1", port: 18088, usernameVariable: nil, passwordVariable: nil)])
do {
    try store.save(record)
} catch {
    exit(72)
}
if stage == "after-record" { crash() }

// Шаг 7: запуск процесса с маркером экземпляра.
let exited = DispatchSemaphore(value: 0)
do {
    _ = try FoundationProcessLauncher().launch(
        ProcessLaunchRequest(
            executablePath: executable, arguments: ["-c", "/dev/stdin"],
            environment: [OwnershipVerifier.markerVariable: marker],
            standardInput: Data("[Interface]\n".utf8), workingDirectory: NSHomeDirectory()),
        output: DiscardingOutputConsumer()
    ) { _ in exited.signal() }
} catch {
    exit(73)
}

// Шаг 8: подтверждение принадлежности.
let verifier = OwnershipVerifier(inspector: inspector, currentUserID: getuid())
var check = verifier.check(record)
for _ in 0..<100 {
    if case .own = check { break }
    usleep(20_000)
    check = verifier.check(record)
}
guard case .own(let owned) = check else { exit(74) }
if stage == "after-launch" { crash() }

// Шаг 9: запись дополнена.
do {
    try store.save(
        record.running(pid: owned.token.pid, pidVersion: owned.token.pidVersion, processStartTime: owned.traits.startTime))
} catch {
    exit(75)
}
if stage == "after-running" { crash() }

// Процесс завершён, запись ещё не удалена.
guard stage == "after-exit" else { exit(64) }
_ = AuditTokenSignalSender().send(.interrupt, to: owned.token)
_ = exited.wait(timeout: .now() + 10)
crash()
