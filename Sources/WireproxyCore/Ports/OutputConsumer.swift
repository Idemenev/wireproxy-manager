/// Порт потребителя вывода управляемого процесса (R-07).
public protocol OutputConsumer: Sendable {
    /// Одна датаграмма вывода. Буфер действителен только на время вызова:
    /// читатель использует его повторно (R-14).
    func consume(datagram: UnsafeRawBufferPointer)

    /// Процесс завершился, очередь вычитана до конца.
    func outputEnded()
}
