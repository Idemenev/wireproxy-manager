import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Потери вывода не мешают работе процесса (SC-024, сценарий 23 истории 3):
/// чтение вывода приостановлено, заглушка пишет до ошибки переполнения
/// очереди, затем запись длиннее транспортного предела. Во время переполнения
/// и после него запрос проходит через прокси заглушки к целевому серверу
/// теста; процесс не остановлен и не перезапущен; следующая запись получена и
/// сохранена. Хранилище логов — настоящее, во временном каталоге; только loopback.
@Suite struct LogLossAcceptanceTests {
    /// Потребитель вывода, чтение которого тест приостанавливает: обработка
    /// первой датаграммы ждёт, пока тест не возобновит чтение. Очередь сокета
    /// при этом заполняется по-настоящему.
    final class PausedOutput: OutputConsumer {
        private let resumed = DispatchSemaphore(value: 0)
        private let isPaused = Mutex(true)
        private let inner = Mutex<(any OutputConsumer)?>(nil)

        func wrap(_ consumer: any OutputConsumer) -> any OutputConsumer {
            inner.withLock { $0 = consumer }
            return self
        }

        func consume(datagram: UnsafeRawBufferPointer) {
            if isPaused.withLock({ $0 }) { resumed.wait() }
            inner.withLock { $0 }?.consume(datagram: datagram)
        }

        func outputEnded() { inner.withLock { $0 }?.outputEnded() }

        func resume() {
            let wasPaused = isPaused.withLock { paused -> Bool in
                defer { paused = false }
                return paused
            }
            if wasPaused { resumed.signal() }
        }
    }

    @Test(.timeLimit(.minutes(1))) func overflowAndATooLongRecordDoNotStopTheProxy() async throws {
        let origin = try LoopbackOrigin()
        let output = PausedOutput()
        let stand = try AcceptanceStand(logs: .init(wrapOutput: { output.wrap($0) }))
        defer {
            output.resume()
            stand.cleanUp()
        }
        let store = try #require(stand.logs)
        // Первая запись задерживает чтение; затем запись длиннее предела 131 072 байт —
        // пока очередь не заполнена; затем — до ошибки переполнения; после паузы — следующая.
        try stand.fake.writeControl(
            #"""
            {"run": {"httpProxy": "127.0.0.1:\#(stand.port)", "writes": [
              {"text": "before overflow\n"},
              {"bytes": 140000},
              {"bytes": 999, "untilFailure": true, "pauseMilliseconds": 1500},
              {"text": "after overflow\n"}
            ]}}
            """#)

        #expect(await stand.supervisor.start() == .accepted)
        #expect(await stand.status.process == .running)
        let pid = try #require(await stand.status.managed?.token?.pid)

        // Раздельно (ревью US3, блокер 6): слишком большая датаграмма отклонена как
        // слишком большая, затем очередь заполнена до отказа.
        let overflow = try #require(stand.fake.waitForWrites(entries: 3))
        #expect(overflow.entryFailures.prefix(3) == [0, 1, 1])
        #expect(overflow.entryErrnos.dropFirst().prefix(2) == [EMSGSIZE, ENOBUFS])
        // Во время переполнения запрос проходит через прокси.
        #expect(origin.getThroughProxy(port: stand.port).hasPrefix("HTTP/1.1 204"))

        // Чтение возобновлено: следующая запись получена и сохранена.
        output.resume()
        #expect(
            await stand.eventually(.seconds(10)) {
                store.latestRecords(limit: 5).contains { $0.text == Data("after overflow".utf8) && $0.source == .wireproxy }
            })
        // Запись, полученная до переполнения, тоже сохранена; длинной записи нет.
        let records = store.latestRecords(limit: 10_000)
        #expect(records.contains { $0.text == Data("before overflow".utf8) })
        #expect(records.allSatisfy { $0.text.count < 140_000 })
        // После переполнения запрос проходит; процесс тот же, не останавливался и не перезапускался.
        #expect(origin.getThroughProxy(port: stand.port).hasPrefix("HTTP/1.1 204"))
        #expect(await stand.status.process == .running)
        #expect(await stand.status.managed?.token?.pid == pid)
        #expect(try stand.runPIDs() == [pid])
        #expect(!stand.statuses.all.contains { $0.process == .stopping || $0.process.isFailed })

        _ = await stand.supervisor.stop()
        #expect(await stand.status.process == .stopped)
    }
}
