// wpm-config-check — проверка конфигурации на соответствие подмножеству
// (R-03, contracts/config-subset.md, quickstart.md).
//
// Печатает `configuration accepted` либо вид отказа и имя файла. Режим
// `--sockets` печатает только виды секций, адреса и порты локальных сервисов.
// Содержимого конфигурации, ключей, имён и паролей утилита не выводит.
// Процессов она не запускает и файлов не изменяет.

import Foundation
import WireproxyCore
import WireproxySystem

func write(_ text: String, to stream: UnsafeMutablePointer<FILE>) {
    fputs(text + "\n", stream)
}

var arguments = Array(CommandLine.arguments.dropFirst())
let listsSockets = arguments.first == "--sockets"
if listsSockets { arguments.removeFirst() }
guard arguments.count == 1, !arguments[0].hasPrefix("--") else {
    write("usage: wpm-config-check [--sockets] <configuration file>", to: stderr)
    exit(64)
}

// Сообщение называет файл полным путём.
let path = URL(fileURLWithPath: arguments[0]).standardizedFileURL.path
let preparation = ConfigPreparation(reader: SystemConfigFileReader()) { ProcessInfo.processInfo.environment }

switch preparation.snapshot(configPath: path) {
case .failure(let refusal):
    write(MessageCatalogue.text(for: refusal.message), to: stdout)
    exit(1)
case .success(let snapshot):
    if listsSockets {
        for (listener, address) in zip(snapshot.listeners, snapshot.listenAddresses) {
            write("\(listener.kind.rawValue) \(address.transport == .udp ? "udp" : "tcp") \(listener.host) \(listener.port)", to: stdout)
        }
    } else {
        write("configuration accepted", to: stdout)
    }
}
