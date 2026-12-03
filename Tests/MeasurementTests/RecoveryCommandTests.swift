import Foundation
import Testing
import wpm_measure

/// Подсказка восстановления `wpm-measure suspend` (P1.1): команда называет
/// каталог приложения замера, в виде, который оболочка разбирает обратно в
/// тот же путь. Без каталога `--recover` взял бы каталог по умолчанию — и мог
/// бы возобновить чужой экземпляр, оставив приостановленный как есть.
/// Сигналы не отправляются: команда только разбирается оболочкой.
@Suite struct RecoveryCommandTests {
    @Test(arguments: ["/tmp/wpm-recovery", "/Users/me/Library/Application Support/WireproxyManager", "/tmp/it's $HOME `x` \"q\""])
    func theCommandNamesTheDirectoryAndTheShellReadsItBack(path: String) throws {
        let command = Suspension.recoveryCommand(executable: "/opt/wpm tools/wpm-measure", directory: URL(fileURLWithPath: path))
        // Оболочка разбирает команду на слова, ничего не выполняя: printf выводит каждое слово отдельной строкой.
        let outcome = try NetworkScriptsTests.run("/bin/bash", ["-c", "eval \"set -- $1\"; printf '%s\\n' \"$@\"", "bash", command])
        #expect(outcome.exitCode == 0)
        #expect(outcome.output == ["/opt/wpm tools/wpm-measure", "suspend", "--app-directory", path, "--recover"].map { $0 + "\n" }.joined(), "\(command)")
    }

    /// Относительный `--app-directory` команда называет абсолютным путём от
    /// рабочей папки замера: её выполняют из другой папки.
    @Test func aRelativeDirectoryIsNamedByItsAbsolutePath() {
        let command = Suspension.recoveryCommand(executable: "/opt/wpm-measure", directory: URL(fileURLWithPath: "wpm rel"))
        #expect(command == "'/opt/wpm-measure' suspend --app-directory '\(FileManager.default.currentDirectoryPath)/wpm rel' --recover")
    }
}
