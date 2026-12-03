import Foundation

/// Разбор ответа SOCKS5 на запрос соединения (RFC 1928, раздел 6) — без
/// обращений к сети: на вход идут все накопленные байты, а потреблять их или
/// ждать ещё, решает вызывающий. Промежуточного состояния нет, поэтому ответ,
/// пришедший частями, разбирается так же, как пришедший целиком.
package enum SocksReply {
    /// Наибольшая длина ответа: заголовок, байт длины, имя в 255 байт и порт.
    package static let maximumLength = 262

    package enum Parse: Equatable, Sendable {
        /// Ответ пришёл не весь: всего нужно не меньше `needed` байт.
        case incomplete(needed: Int)
        /// Туннель открыт; ответ занимает `consumed` байт.
        case accepted(consumed: Int)
        /// Прокси отказал либо ответ не соответствует протоколу.
        case rejected
    }

    package static func parse(_ bytes: [UInt8]) -> Parse {
        // Версия 5, ответ «успех», зарезервированный байт 0: отказ виден сразу, остаток ждать незачем.
        if bytes.count > 0, bytes[0] != 5 { return .rejected }
        if bytes.count > 1, bytes[1] != 0 { return .rejected }
        if bytes.count > 2, bytes[2] != 0 { return .rejected }
        guard bytes.count > 3 else { return .incomplete(needed: 4) }
        // Длина адреса `BND.ADDR`: IPv4, IPv6 либо доменное имя с байтом длины.
        let address: Int
        switch bytes[3] {
        case 1: address = 4
        case 4: address = 16
        case 3:
            guard bytes.count > 4 else { return .incomplete(needed: 5) }
            guard bytes[4] > 0 else { return .rejected }
            address = 1 + Int(bytes[4])
        default: return .rejected
        }
        // Заголовок, адрес и порт.
        let length = 4 + address + 2
        return bytes.count < length ? .incomplete(needed: length) : .accepted(consumed: length)
    }
}

/// Разбор начала ответа HTTP/1.x (RFC 9112, раздел 4) — без обращений к сети.
/// Один и тот же разбор служит ответу прокси на CONNECT и ответу цели:
/// строгая строка состояния, пределы длины, пропуск промежуточных ответов.
package enum HTTPResponseHead {
    /// Наибольшая длина строки состояния без завершающих CR LF.
    package static let statusLineLimit = 1024
    /// Наибольшая длина строки состояния вместе с заголовками и пустой строкой.
    package static let headLimit = 8192

    package enum Parse: Equatable, Sendable {
        /// Байт недостаточно.
        case incomplete
        /// Это не ответ HTTP/1.x либо превышен предел длины.
        case malformed
        /// Промежуточный ответ 1xx, кроме 101: его `consumed` байт пропускаются, за ним ждут следующий ответ.
        case interim(consumed: Int)
        /// Итоговый ответ с этим кодом; разобрано `consumed` байт.
        case final(status: Int, consumed: Int)
    }

    /// Код из строки состояния: `HTTP/1.` и цифра, пробел, три цифры кода от
    /// 100 до 599, затем конец строки либо пробел и пояснение. В пояснении
    /// допустимы табуляция, пробел, печатные знаки ASCII и байты старше 0x7F
    /// (RFC 9112, раздел 4); управляющий байт, в том числе одиночный CR либо
    /// LF, делает строку не строкой состояния.
    package static func status(ofLine line: [UInt8]) -> Int? {
        let version = Array("HTTP/1.".utf8)
        func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
        func isReasonByte(_ byte: UInt8) -> Bool { byte == 0x09 || (0x20...0x7E).contains(byte) || byte >= 0x80 }
        guard line.count >= 12, line.starts(with: version), isDigit(line[7]), line[8] == 0x20, line[9...11].allSatisfy(isDigit),
            line.count == 12 || (line[12] == 0x20 && line[13...].allSatisfy(isReasonByte))
        else { return nil }
        let code = line[9...11].reduce(0) { $0 * 10 + Int($1 - 0x30) }
        return (100...599).contains(code) ? code : nil
    }

    /// Строка заголовка: имя поля, двоеточие, значение (RFC 9112, раздел 5).
    /// Имя — непустое слово из букв, цифр и знаков ``!#$%&'*+-.^_`|~``, сразу
    /// за ним двоеточие; в значении допустимы табуляция, пробел, печатные
    /// знаки ASCII и байты старше 0x7F. Пробел перед двоеточием, строка,
    /// начатая пробелом либо табуляцией (устаревший перенос), управляющий
    /// байт, строка без двоеточия — не строка заголовка. Смысл значения не
    /// разбирается.
    package static func isFieldLine(_ line: [UInt8]) -> Bool {
        func isNameByte(_ byte: UInt8) -> Bool {
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: true
            // ! # $ % & ' * + - . ^ _ ` | ~
            case 0x21, 0x23...0x27, 0x2A, 0x2B, 0x2D, 0x2E, 0x5E...0x60, 0x7C, 0x7E: true
            default: false
            }
        }
        func isValueByte(_ byte: UInt8) -> Bool { byte == 0x09 || (0x20...0x7E).contains(byte) || byte >= 0x80 }
        guard let colon = line.firstIndex(of: 0x3A), colon > 0 else { return false }
        return line[..<colon].allSatisfy(isNameByte) && line[(colon + 1)...].allSatisfy(isValueByte)
    }

    /// Первое вхождение `pattern` в `bytes`, которое начинается не раньше `start` и кончается не позже `end`.
    private static func index(of pattern: [UInt8], in bytes: [UInt8], from start: Int, endingBy end: Int) -> Int? {
        let last = min(bytes.count, end) - pattern.count
        guard last >= start else { return nil }
        return (start...last).first { bytes[$0..<($0 + pattern.count)].elementsEqual(pattern) }
    }

    /// Разбирает первый ответ в накопленных байтах. `wholeHead` — нужен ли
    /// итоговый ответ вместе с заголовками: за ответом прокси идут байты
    /// туннеля, поэтому его заголовки потребляются целиком; заголовки
    /// итогового ответа цели пробе не нужны и не читаются. Заголовки,
    /// которые потребляются, — ответа прокси и промежуточных ответов —
    /// проверяются построчно.
    package static func parse(_ bytes: [UInt8], wholeHead: Bool) -> Parse {
        // Строка состояния: конец строки — в пределах её наибольшей длины.
        guard let lineEnd = index(of: [0x0D, 0x0A], in: bytes, from: 0, endingBy: statusLineLimit + 2) else {
            return bytes.count >= statusLineLimit + 2 ? .malformed : .incomplete
        }
        guard let status = status(ofLine: Array(bytes[..<lineEnd])) else { return .malformed }
        // 101 меняет протокол соединения: это итог, а не промежуточный ответ (RFC 9110, раздел 15.2).
        let isInterim = (100...199).contains(status) && status != 101
        if !isInterim, !wholeHead { return .final(status: status, consumed: lineEnd + 2) }
        // Заголовки — строка за строкой до пустой; блок целиком — в пределах
        // наибольшей длины. Каждая строка проверяется: иначе следующая строка
        // состояния, не отделённая пустой строкой, сошла бы за заголовок.
        var start = lineEnd + 2
        while true {
            guard let end = index(of: [0x0D, 0x0A], in: bytes, from: start, endingBy: headLimit) else {
                return bytes.count >= headLimit ? .malformed : .incomplete
            }
            if end == start { return isInterim ? .interim(consumed: end + 2) : .final(status: status, consumed: end + 2) }
            guard isFieldLine(Array(bytes[start..<end])) else { return .malformed }
            start = end + 2
        }
    }
}
