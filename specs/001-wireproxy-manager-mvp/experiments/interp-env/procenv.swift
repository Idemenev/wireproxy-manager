// Минимальная экспериментальная программа. Не является частью Wireproxy
// Manager. Запускает /usr/bin/env через Foundation.Process с явно заданным
// окружением и печатает имена переменных, которые получил дочерний процесс.
// Запуск: procenv
import Foundation

let child = Process()
child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
child.environment = ["WIREPROXY_MANAGER_ENV_1": "value-1", "WIREPROXY_MANAGER_TOKEN": "marker"]
let output = Pipe()
child.standardOutput = output
try child.run()
let data = output.fileHandleForReading.readDataToEndOfFile()
child.waitUntilExit()

let names = String(decoding: data, as: UTF8.self).split(separator: "\n")
    .map { String($0.split(separator: "=", maxSplits: 1)[0]) }.sorted()
let parent = ProcessInfo.processInfo.environment.keys
let control = ["DYLD_FALLBACK_LIBRARY_PATH", "GODEBUG", "WIREPROXY_ADMIN", "HTTP_PROXY", "PATH", "HOME"]
print("  parent has: \(control.filter { parent.contains($0) }.joined(separator: ", "))")
print("  child received \(names.count) variable(s): \(names.joined(separator: ", "))")
