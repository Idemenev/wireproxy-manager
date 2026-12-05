import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Скорость чтения вывода (R-25): заглушка пишет 200 000 записей по 100 байт с
/// темпом 20 000 записей в секунду в настоящий датаграммный сокет; читатель,
/// сборщик строк и хранилище логов — те же, что в приложении, хранилище — во
/// временном каталоге. Провал — только если запись заглушки ждала или запрос
/// через прокси заглушки во время потока не прошёл. Доля полученных записей
/// печатается для сравнения с прежним прогоном и на прохождение не влияет
/// (FR-033). Только loopback.
@Suite(.serialized) struct OutputThroughputTests {
    static let records = 200_000
    static let perSecond = 20_000
    /// Самый долгий вызов записи, который ещё не считается ожиданием. Запись в
    /// датаграммный сокет либо принимается, либо сразу отклоняется (R-07);
    /// порог отделяет это от остановки записи на время чтения.
    static let waitThreshold: UInt64 = 100_000_000

    @Test(.timeLimit(.minutes(2))) func theWriterNeverWaitsAndTheProxyServesDuringTheStream() throws {
        let origin = try LoopbackOrigin()
        let proxyPort = try #require(LoopbackPort.free())
        let fake = try FakeWireproxyInstallation()
        // Две половины потока подряд, без паузы: отчёт после первой — отметка середины потока.
        let half = #"{"bytes": 99, "count": \#(Self.records / 2), "perSecond": \#(Self.perSecond)}"#
        // Срок жизни с запасом (поток — около 10 с): заглушка не останется после теста.
        try fake.writeControl(
            #"{"run": {"httpProxy": "127.0.0.1:\#(proxyPort)", "writes": [\#(half), \#(half)], "exitAfterMilliseconds": 90000}}"#)
        let temporary = try TemporaryDirectory(prefix: "wpm-throughput")
        let received = Mutex(0)
        let store = SegmentedLogStore(logs: temporary.url.appendingPathComponent("Logs")) { event in
            if case .appended(let record, _) = event, record.text.count == 99 { received.withLock { $0 += 1 } }
        }
        #expect(store.state == .available)

        let pair = try OutputSocketPair.make().get()
        let reader = OutputReader(descriptor: pair.applicationEnd, consumer: LogPipeline(store: store, state: store.state, clock: SystemClock()))
        reader.start()
        let process = Process()
        process.executableURL = fake.executableURL
        process.arguments = ["-c", "/dev/stdin"]
        process.environment = [:]
        process.standardInput = FileHandle.nullDevice
        let processEnd = FileHandle(fileDescriptor: pair.processEnd, closeOnDealloc: false)
        process.standardOutput = processEnd
        process.standardError = processEnd
        try process.run()
        pair.closeProcessEnd()
        let signals = TestProcessSignals.system
        let token = try signals.token(process.processIdentifier)
        defer {
            signals.terminate(token)
            reader.finish()
        }

        // Запрос через прокси заглушки посреди потока (целевое ревью US3 №6). Отчёт
        // после первой половины — только сигнал начать; вердикт — по монотонному
        // времени: запрос начат после первого фактического вызова записи и
        // закончен раньше последнего, от сохранения отчёта он не зависит.
        _ = try fake.waitForJournal(count: 1)
        _ = try #require(fake.waitForWrites(entries: 1, timeout: 30))
        let requestStarted = DispatchTime.now().uptimeNanoseconds
        let response = origin.getThroughProxy(port: proxyPort)
        let requestEnded = DispatchTime.now().uptimeNanoseconds
        let report = try #require(fake.waitForWrites(timeout: 60))
        #expect(response.hasPrefix("HTTP/1.1 204"))
        let first = try #require(report.firstCallStartedNanoseconds)
        let last = try #require(report.lastCallEndedNanoseconds)
        #expect(first < requestStarted && requestEnded < last, "the request was not inside the stream")
        #expect(report.calls == Self.records)
        #expect(report.longestCallNanoseconds < Self.waitThreshold, "the longest write took \(report.longestCallNanoseconds) ns")

        // Очередь вычитывается до конца; затем — доля полученных записей, для сведения.
        Thread.sleep(forTimeInterval: 1)
        let count = received.withLock { $0 }
        let share = Double(count) / Double(Self.records) * 100
        print(
            "OutputThroughput: received \(count) of \(Self.records) records (\(String(format: "%.2f", share))%), "
                + "failed writes \(report.failures), longest write \(report.longestCallNanoseconds / 1000) µs")
    }
}
