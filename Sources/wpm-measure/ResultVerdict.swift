import Foundation
import WireproxyCore

/// Вердикт замеров срока показа результата (P1.8; SC-004, FR-068): по
/// наблюдениям значка и строк меню с монотонными отметками начала и конца.
package enum ResultVerdict {
    package enum Content: String, Sendable, Equatable {
        /// Требуемый результат показан полностью.
        case complete
        /// Результат ещё не показан либо показан не полностью.
        case incomplete
        /// Прочитать не удалось: о результате наблюдение ничего не говорит.
        case unreadable
    }

    package struct Observation: Sendable, Equatable {
        package var start: UInt64
        package var end: UInt64
        package var content: Content

        package init(start: UInt64, end: UInt64, content: Content) {
            self.start = start
            self.end = end
            self.content = content
        }
    }

    package enum Verdict: Sendable, Equatable {
        case pass(elapsed: UInt64)
        case fail(String)
        case notCounted(String)
    }

    /// Вердикт по наблюдениям в порядке их выполнения; предел — `since + limit`.
    /// Наблюдение говорит о моменте где-то между своим началом и концом, поэтому:
    /// - PASS — первое полное наблюдение закончилось не позже предела;
    /// - FAIL — до полного наблюдения было неполное, начатое после предела:
    ///   результат в какой-то момент после предела ещё не был показан;
    /// - NOT COUNTED — всё остальное: полное наблюдение пересекло предел,
    ///   результат не наблюдался, читать не удавалось.
    /// Нечитаемые наблюдения о результате ничего не говорят. Округления нет.
    package static func judge(_ observations: [Observation], since: UInt64, limit: UInt64) -> Verdict {
        let deadline = since + limit
        for observation in observations {
            switch observation.content {
            case .unreadable:
                continue
            case .incomplete:
                if observation.start > deadline { return .fail("the result was not shown \(seconds(limit)) s after the start") }
            case .complete:
                if observation.end <= deadline { return .pass(elapsed: observation.end - since) }
                return .notCounted("the observation that saw the result ended after the limit, and no earlier one proves it late")
            }
        }
        return .notCounted("the result was not observed")
    }

    static func seconds(_ nanoseconds: UInt64) -> String {
        String(format: "%.9f", Double(nanoseconds) / 1e9)
    }
}

/// Полнота строк прокси в меню (P1.8): каждый прокси записи экземпляра — одной
/// строкой `Unavailable`, под ней — причина.
package enum ProxySet {
    /// Начало строки прокси в меню (contracts/ui.md): вид, адрес, порт, состояние.
    package static func prefix(of proxy: InstanceRecord.Proxy) -> String {
        let kind = proxy.kind == .http ? "HTTP" : "SOCKS5"
        let host = proxy.host.contains(":") ? "[\(proxy.host)]" : proxy.host
        return "\(kind) \(host):\(proxy.port)  Unavailable"
    }

    /// Полный набор: строк прокси столько же, сколько прокси в записи; у
    /// каждого прокси записи — ровно одна строка `Unavailable`, под ней — `reason`.
    package static func isComplete(_ titles: [String], expected: [InstanceRecord.Proxy], reason: String = "Connection timed out") -> Bool {
        guard !expected.isEmpty else { return false }
        let proxyLines = titles.indices.filter { titles[$0].hasPrefix("HTTP ") || titles[$0].hasPrefix("SOCKS5 ") }
        guard proxyLines.count == expected.count else { return false }
        for proxy in expected {
            let wanted = prefix(of: proxy)
            let matching = proxyLines.filter { titles[$0] == wanted || titles[$0].hasPrefix(wanted + " ") }
            guard matching.count == 1, let line = matching.first, line + 1 < titles.count, titles[line + 1] == reason else { return false }
        }
        return true
    }
}
