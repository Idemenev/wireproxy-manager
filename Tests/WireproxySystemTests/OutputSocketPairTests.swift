import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Пара датаграммных сокетов вывода и чтение по событию (R-07).
@Suite struct OutputSocketPairTests {
    static func send(_ bytes: [UInt8], to descriptor: Int32) -> Int32 {
        bytes.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) } >= 0 ? 0 : errno
    }

    static func wait(_ timeout: TimeInterval = 5, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { usleep(2000) }
        return condition()
    }

    @Test func requestedBufferSizesAreAppliedAndReadBack() throws {
        let pair = try OutputSocketPair.make().get()
        defer {
            close(pair.applicationEnd)
            pair.closeProcessEnd()
        }

        #expect(pair.requestedSendBuffer == 131_072)
        #expect(pair.requestedReceiveBuffer == 4_194_304)
        #expect(pair.actualSendBuffer >= 131_072)
        #expect(pair.actualReceiveBuffer >= 4_194_304)
        #expect(!pair.isSmallerThanRequested)
        #expect(pair.diagnostic == nil)

        // Фактические значения — те, что сообщает система.
        var value: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(pair.processEnd, SOL_SOCKET, SO_SNDBUF, &value, &length)
        #expect(Int(value) == pair.actualSendBuffer)
        getsockopt(pair.applicationEnd, SOL_SOCKET, SO_RCVBUF, &value, &length)
        #expect(Int(value) == pair.actualReceiveBuffer)
    }

    @Test func smallerActualBufferGivesTheApplicationMessage() throws {
        // Столько система не даст: остаётся фактический размер.
        let pair = try OutputSocketPair.make(requestedSendBuffer: 1 << 30, requestedReceiveBuffer: 1 << 30).get()
        defer {
            close(pair.applicationEnd)
            pair.closeProcessEnd()
        }

        #expect(pair.actualSendBuffer > 0 && pair.actualSendBuffer < 1 << 30)
        #expect(pair.isSmallerThanRequested)
        #expect(pair.diagnostic == .outputBufferSmallerThanRequested)
        #expect(pair.diagnostic.map(MessageCatalogue.text(for:)) == "Process output buffer is smaller than requested.")
    }

    @Test func datagramsAreDeliveredToTheConsumerInOrder() throws {
        let pair = try OutputSocketPair.make().get()
        defer { pair.closeProcessEnd() }
        let consumer = FakeOutputConsumer()
        let reader = OutputReader(descriptor: pair.applicationEnd, consumer: consumer)
        reader.start()

        let datagrams = [Array("first line\n".utf8), Array("second ".utf8), [UInt8](repeating: 0x41, count: 131_072)]
        for datagram in datagrams {
            #expect(Self.send(datagram, to: pair.processEnd) == 0)
        }

        #expect(Self.wait { consumer.datagrams.count == 3 })
        #expect(consumer.datagrams == datagrams)
        #expect(!consumer.ended)
        reader.finish()
        #expect(consumer.ended)
    }

    @Test func writerDoesNotWaitWhenTheQueueIsNotRead() throws {
        let pair = try OutputSocketPair.make().get()
        defer {
            close(pair.applicationEnd)
            pair.closeProcessEnd()
        }
        let datagram = [UInt8](repeating: 0x42, count: 65_536)
        let started = Date()
        var accepted = 0
        var failure: Int32 = 0

        while failure == 0, accepted < 10_000 {
            failure = Self.send(datagram, to: pair.processEnd)
            if failure == 0 { accepted += 1 }
        }

        // Очередь заполнена: запись сразу возвращает ошибку, писатель не остановлен.
        #expect(failure == ENOBUFS)
        #expect(accepted >= 1 && accepted < 10_000)
        #expect(Date().timeIntervalSince(started) < 2)
        // Запись длиннее транспортного предела не принимается вовсе.
        #expect(Self.send([UInt8](repeating: 0x43, count: 131_073), to: pair.processEnd) == EMSGSIZE)
    }

    @Test func queueIsReadUntilEmptyAfterTheProcessEnded() throws {
        let pair = try OutputSocketPair.make().get()
        let consumer = FakeOutputConsumer()
        let reader = OutputReader(descriptor: pair.applicationEnd, consumer: consumer)
        let datagrams = (0..<200).map { Array("line \($0)\n".utf8) }
        for datagram in datagrams {
            #expect(Self.send(datagram, to: pair.processEnd) == 0)
        }
        pair.closeProcessEnd()

        // Чтение начато и сразу завершено: всё, что было в очереди, доставлено.
        reader.start()
        reader.finish()

        #expect(consumer.datagrams == datagrams)
        #expect(consumer.ended)
        reader.finish()
        #expect(consumer.datagrams.count == 200)
    }

    @Test func stubWritesWithAnUnreadQueueAndInheritsOnlyItsEnd() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"run": {"stderrLines": ["starting", "secret wpm-test-secret-55aa"], "exitAfterMilliseconds": 400, "exitCode": 7}}"#)
        let pair = try OutputSocketPair.make().get()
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
        _ = try fake.waitForJournal(count: 1)

        // У процесса только три дескриптора: stdin и его конец сокета как stdout и stderr.
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: 64)
        let bytes = proc_pidinfo(
            process.processIdentifier, PROC_PIDLISTFDS, 0, &descriptors,
            Int32(descriptors.count * MemoryLayout<proc_fdinfo>.size))
        let listed = descriptors.prefix(Int(bytes) / MemoryLayout<proc_fdinfo>.size)
        #expect(listed.map(\.proc_fd).sorted() == [0, 1, 2])
        #expect(listed.filter { $0.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) }.count == 2)

        // Очередь никто не читает, а процесс завершается сам и в срок.
        process.waitUntilExit()
        #expect(process.terminationStatus == 7)

        let consumer = FakeOutputConsumer()
        let reader = OutputReader(descriptor: pair.applicationEnd, consumer: consumer)
        reader.start()
        reader.finish()
        #expect(consumer.datagrams.map { String(decoding: $0, as: UTF8.self) } == ["starting\n", "secret wpm-test-secret-55aa\n"])
        #expect(consumer.ended)
    }

    /// Признак, по которому тест узнаёт сокет: значение параметра `SO_RCVLOWAT`.
    static let knownSocketMark: Int32 = 77

    @Test(arguments: [0, 1])
    func closeOnExecFailureIsReportedAndBothDescriptorsAreReleased(failingCall: Int) throws {
        var calls = 0
        var failed: Int32 = -1
        var watch: Int32 = -1
        let result = OutputSocketPair.make(closeOnExec: { descriptor in
            defer { calls += 1 }
            guard calls == failingCall else { return OutputSocketPair.setCloseOnExec(descriptor) }
            // Копия дескриптора остаётся у теста: по ней видно судьбу обоих концов пары.
            failed = descriptor
            watch = dup(descriptor)
            return EMFILE
        })
        defer { if watch >= 0 { close(watch) } }
        var failureCode: Int32?
        switch result {
        case .success(let pair):
            close(pair.applicationEnd)
            pair.closeProcessEnd()
        case .failure(let failure):
            failureCode = failure.systemErrorCode
        }

        #expect(failureCode == EMFILE)
        try #require(watch >= 0)

        // Другой конец пары закрыт: чтение из копии не ждёт данных, а сообщает о закрытии.
        var byte: UInt8 = 0
        let received = recv(watch, &byte, 1, MSG_DONTWAIT)
        #expect(!(received == -1 && errno == EAGAIN))

        // Сам дескриптор закрыт: его номер больше не указывает на помеченный сокет.
        var mark = Self.knownSocketMark
        #expect(setsockopt(watch, SOL_SOCKET, SO_RCVLOWAT, &mark, socklen_t(MemoryLayout<Int32>.size)) == 0)
        var value: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        let status = getsockopt(failed, SOL_SOCKET, SO_RCVLOWAT, &value, &length)
        #expect(status != 0 || value != Self.knownSocketMark)
    }
}
