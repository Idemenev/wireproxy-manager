// procfile — минимальная экспериментальная программа. Не является частью
// Wireproxy Manager. Проверяет, что Foundation.Process принимает дескриптор
// обычного файла для stdout и stderr и что режим дописывания (O_APPEND)
// сохраняется: после усечения файла запись продолжается с его начала.
import Foundation

let child = CommandLine.arguments[1], path = CommandLine.arguments[2]
let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0o600)
let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
let process = Process()
process.executableURL = URL(fileURLWithPath: child)
process.arguments = ["-mode", "steady", "-n", "300", "-interval", "2ms"]
process.environment = [:]
process.standardInput = FileHandle.nullDevice
process.standardOutput = handle
process.standardError = handle
try process.run()
usleep(300_000)
var st = stat()
fstat(fd, &st)
let before = st.st_size
ftruncate(fd, 0)
process.waitUntilExit()
fstat(fd, &st)
let data = FileManager.default.contents(atPath: path) ?? Data()
let lines = data.split(separator: 10).count
print("exit code \(process.terminationStatus); size before truncation \(before), final size \(st.st_size), "
    + "lines after truncation \(lines) of 300, starts with zero bytes: \(data.first == 0)")

// Вторая проверка: предел размера файла задаётся в запускающем процессе на
// время запуска и сразу возвращается; дочерний процесс наследует предел.
let path2 = path + ".limit"
let fd2 = open(path2, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0o600)
let handle2 = FileHandle(fileDescriptor: fd2, closeOnDealloc: false)
let limited = Process()
limited.executableURL = URL(fileURLWithPath: child)
limited.arguments = ["-mode", "steady", "-n", "300", "-interval", "2ms"]
limited.environment = [:]
limited.standardInput = FileHandle.nullDevice
limited.standardOutput = handle2
limited.standardError = handle2
var saved = rlimit()
getrlimit(RLIMIT_FSIZE, &saved)
var lowered = rlimit(rlim_cur: 8192, rlim_max: saved.rlim_max)
setrlimit(RLIMIT_FSIZE, &lowered)
try limited.run()
setrlimit(RLIMIT_FSIZE, &saved)
var now = rlimit()
getrlimit(RLIMIT_FSIZE, &now)
limited.waitUntilExit()
fstat(fd2, &st)
print("with a limit of 8192 bytes set around the launch: exit code \(limited.terminationStatus), "
    + "file size \(st.st_size); launcher limit restored: \(now.rlim_cur == saved.rlim_cur)")

