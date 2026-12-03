import Foundation
import Network
import Security
import Synchronization
import WireproxyCore

/// Проба соединения (R-12, запасной вариант). Открывает одно соединение — с
/// адресом прокси на loopback — и больше никаких: прямое соединение с адресом
/// проверки невозможно по построению (FR-048). Рукопожатие с прокси выполняет
/// `ProxyHandshake`, TLS поверх туннеля — системный, запрос `GET` отправляется
/// вручную, из ответа читается только строка состояния. Перенаправления не
/// выполняются, повторов, кеша и cookie нет.
public struct TunnelProbe: ConnectivityProbe {
    /// Политика доверия сертификату адреса проверки. В приложении — системная
    /// проверка сертификата и имени узла; в тестах — тот же системный расчёт
    /// доверия, но от тестового корневого сертификата. Других отличий нет.
    public enum TrustPolicy: Sendable {
        case system
        /// Доверять только цепочкам от этих корневых сертификатов (DER).
        case anchors([Data])
    }

    private let trust: TrustPolicy

    public init(trust: TrustPolicy = .system) {
        self.trust = trust
    }

    public func check(_ request: ProbeRequest, permit: CheckPermit) async -> ProbeOutcome {
        await perform(request, permit: permit, observer: nil)
    }

    /// Наблюдение за одной проверкой. Есть только у тестового входа: штатная
    /// проверка ничего не собирает и не запоминает.
    private struct Observer: Sendable {
        /// Итог выбран; соединение, если оно начато, ещё не закрыто. Параметр — его адрес.
        var finishing: @Sendable (_ remoteEndpoint: String?) -> Void
        /// Итог выдаётся ожидающему: вызов — синхронно перед самой выдачей.
        var delivering: @Sendable () -> Void
    }

    /// Проверка вместе со свидетельствами для тестов: адрес единственного
    /// соединения пробы — по нему подтверждается, что соединение шло с прокси;
    /// момент выбора итога; момент выдачи итога ожидающему — после закрытия
    /// соединения, непосредственно перед возобновлением его задачи. По моменту
    /// выдачи тесты измеряют срок: в него входит всё, что проба делает до
    /// выдачи, и не входит задержка исполнителя, который ждёт итог.
    /// `whileFinishing` вызывается, когда итог выбран, до закрытия соединения:
    /// так тест задерживает окончание.
    public func checkCollectingEvidence(
        _ request: ProbeRequest, permit: CheckPermit = .unrestricted, whileFinishing: @escaping @Sendable () -> Void = {}
    ) async -> (outcome: ProbeOutcome, remoteEndpoint: String?, decidedAt: MonotonicInstant?, deliveredAt: MonotonicInstant) {
        let remoteEndpoint = Mutex<String?>(nil)
        let decidedAt = Mutex<MonotonicInstant?>(nil)
        let deliveredAt = Mutex<MonotonicInstant?>(nil)
        let observer = Observer(
            finishing: { endpoint in
                decidedAt.withLock { $0 = Self.clock.now() }
                remoteEndpoint.withLock { $0 = endpoint }
                whileFinishing()
            },
            delivering: { deliveredAt.withLock { $0 = Self.clock.now() } })
        let outcome = await perform(request, permit: permit, observer: observer)
        // Проверка, не дошедшая до соединения, выдаёт итог сразу.
        return (outcome, remoteEndpoint.withLock { $0 }, decidedAt.withLock { $0 }, deliveredAt.withLock { $0 } ?? Self.clock.now())
    }

    private func perform(_ request: ProbeRequest, permit: CheckPermit, observer: Observer?) async -> ProbeOutcome {
        let url = request.checkURL
        // Узел подставляется в запросы раскодированным: узел с пробелом, управляющим
        // символом либо иным посторонним знаком в запрос не идёт, и соединения нет.
        guard let proxyPort = NWEndpoint.Port(rawValue: request.proxyPort), let target = CheckParameters.requestHost(of: url),
            let port = CheckParameters.requestPort(of: url)
        else { return .failure(reason: .connectionFailed, systemErrorCode: nil) }

        // TLS — системный; имя узла для сверки с сертификатом — узел адреса проверки.
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, target)
        if case .anchors(let roots) = trust {
            let anchors = roots.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
            sec_protocol_options_set_verify_block(
                tls.securityProtocolOptions,
                { _, trust, complete in
                    let chain = sec_trust_copy_ref(trust).takeRetainedValue()
                    SecTrustSetPolicies(chain, SecPolicyCreateSSL(true, target as CFString))
                    SecTrustSetAnchorCertificates(chain, anchors as CFArray)
                    SecTrustSetAnchorCertificatesOnly(chain, true)
                    complete(SecTrustEvaluateWithError(chain, nil))
                }, Self.queue)
        }
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        // Соединение — только с адресом на loopback и без системных прокси.
        parameters.requiredInterfaceType = .loopback
        parameters.preferNoProxies = true
        // Рукопожатие с прокси — под TLS.
        parameters.defaultProtocolStack.applicationProtocols.append(
            ProxyHandshake.options(
                isSocks: request.proxyKind == .socks5, host: target, port: port, username: request.credentials?.username,
                password: request.credentials?.password))
        let connection = NWConnection(host: NWEndpoint.Host(request.proxyHost), port: proxyPort, using: parameters)

        // Срок — один на всю проверку и задан планировщиком (FR-026): рукопожатие,
        // TLS и ответ. Шкала та же, что у системных часов приложения. Итог
        // задаётся один раз; на сроке и позже он — тайм-аут, что бы ни пришло:
        // время сверяется при самом выборе итога. Начатое соединение закрывается
        // раньше, чем ожидающий получает итог. Обработчик состояния снимается на
        // любом пути, в том числе если соединение не начиналось: он держит
        // соединение, а оно — его.
        let attempt = ProbeAttempt(
            deadline: request.deadline, now: { Self.clock.now() },
            onFinish: { wasStarted in
                if let observer { observer.finishing(wasStarted ? connection.currentPath?.remoteEndpoint.map { "\($0)" } : nil) }
                connection.stateUpdateHandler = nil
                if wasStarted { connection.cancel() }
            },
            deliver: { continuation, outcome in
                observer?.delivering()
                continuation.resume(returning: outcome)
            })
        let settle: @Sendable (ProbeOutcome) -> Void = { attempt.finish($0) }
        let expected = request.expectedResponse
        // Запрос — `GET` без тела; заголовки — только обязательные для HTTP/1.1.
        var path = url.path(percentEncoded: true)
        if path.isEmpty { path = "/" }
        if let query = url.query(percentEncoded: true) { path += "?" + query }
        // Путь и параметры идут в строку запроса закодированными: пробелов и управляющих символов в них нет.
        guard !path.utf8.contains(where: { $0 <= 0x20 || $0 == 0x7F }) else {
            // Соединение не начиналось; обработчика у него ещё нет.
            return .failure(reason: .connectionFailed, systemErrorCode: nil)
        }
        // Узел IPv6 в заголовке `Host` — в квадратных скобках.
        let named = target.contains(":") ? "[\(target)]" : target
        let authority = url.port == nil ? named : "\(named):\(port)"
        let head = Data("GET \(path) HTTP/1.1\r\nHost: \(authority)\r\nConnection: close\r\n\r\n".utf8)

        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                connection.send(content: head, completion: .contentProcessed { error in
                    if let error { settle(Self.outcome(of: error)) }
                })
                Self.receiveStatus(from: connection, collected: Data()) { settle($0.map { Self.outcome(ofStatus: $0, expected: expected) } ?? $1) }
            case .waiting(let error), .failed(let error):
                settle(Self.outcome(of: error))
            case .cancelled:
                settle(.failure(reason: .connectionFailed, systemErrorCode: nil))
            default:
                break
            }
        }
        // Срок отсчитывают системные часы приложения, своим таймером без допуска на
        // опоздание: очередь соединений пробы, занятая другими проверками, его не задерживает.
        let deadline = Self.clock.schedule(at: request.deadline) { attempt.finish(ProbeAttempt.timedOut) }
        defer { deadline.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                attempt.wait(continuation)
                // Старт соединения решается в одной точке: отмена задачи, срок и
                // допуск планировщика сверяются там же, где оно начинается.
                attempt.begin(permit: permit) { connection.start(queue: Self.queue) }
            }
        } onCancel: {
            // Отмена задачи отменяет запрос.
            attempt.finish(ProbeAttempt.cancelled)
        }
    }

    private static let queue = DispatchQueue(label: "local.wireproxy-manager.probe")
    /// Часы сроков проверок: та же шкала, что у планировщика.
    private static let clock = SystemClock()

    /// Читает ответ цели до строки состояния итогового ответа. Промежуточные
    /// ответы 1xx пропускаются вместе с заголовками; длина строки и блока
    /// заголовков ограничена (`HTTPResponseHead`), время — сроком проверки.
    private static func receiveStatus(
        from connection: NWConnection, collected: Data, _ completion: @escaping @Sendable (Int?, ProbeOutcome) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: HTTPResponseHead.headLimit) { data, _, isComplete, error in
            var collected = collected
            if let data { collected.append(data) }
            let unexpected = ProbeOutcome.failure(reason: .unexpectedResponse, systemErrorCode: nil)
            var isWaiting = false
            while !isWaiting {
                switch HTTPResponseHead.parse(Array(collected), wholeHead: false) {
                case .final(let status, _): return completion(status, unexpected)
                // Ответ не похож на HTTP: кода нет.
                case .malformed: return completion(0, unexpected)
                case .interim(let consumed): collected = Data(collected.dropFirst(consumed))
                case .incomplete: isWaiting = true
                }
            }
            if let error { return completion(nil, outcome(of: error)) }
            // Соединение закрыто без итогового ответа.
            if isComplete { return completion(nil, .failure(reason: .connectionFailed, systemErrorCode: nil)) }
            receiveStatus(from: connection, collected: collected, completion)
        }
    }

    /// Адрес по умолчанию — только код 204; адрес пользователя — любой 2xx.
    /// Перенаправление и любой иной код — неожиданный ответ (FR-022, FR-050).
    static func outcome(ofStatus status: Int, expected: ExpectedResponse) -> ProbeOutcome {
        let isExpected: Bool
        switch expected {
        case .noContent: isExpected = status == 204
        case .anySuccess: isExpected = (200...299).contains(status)
        }
        return isExpected ? .success : .failure(reason: .unexpectedResponse, systemErrorCode: nil)
    }

    /// Соответствие ошибок четырём причинам FR-024. Из ошибки остаётся только код (R-26).
    static func outcome(of error: NWError) -> ProbeOutcome {
        switch error {
        case .tls(let status):
            return .failure(reason: .tlsError, systemErrorCode: status)
        case .posix(let code):
            return .failure(reason: code == .ETIMEDOUT ? .timedOut : .connectionFailed, systemErrorCode: code.rawValue)
        default:
            return .failure(reason: .connectionFailed, systemErrorCode: nil)
        }
    }
}

/// Одна проверка: её итог задаётся один раз — ответом, ошибкой, сроком либо
/// отменой, — после чего остальные события ничего не меняют. Все решения — под
/// одной блокировкой, и всё, от чего они зависят, читается под ней же:
///
/// - выбор итога: время сверяется со сроком при самом выборе, и на сроке
///   либо позже итог — тайм-аут, что бы ни пришло от сети;
/// - старт соединения: итог не задан, допуск планировщика действует, задача
///   не отменена, срок не прошёл — отмена и срок сверяются уже под обеими
///   блокировками, — и тут же сам старт.
///
/// Порядок блокировок один: эта, затем блокировка допуска (`CheckGate`).
/// Под ними вызывается только `NWConnection.start`: он ставит соединение в
/// очередь и возвращается — не ждёт сети и не вызывает обработчики; они
/// приходят позже, в очереди соединений. Обработчик окончания и выдача итога
/// выполняются вне блокировок; начатое соединение закрывается раньше, чем
/// ожидающий получает итог.
package final class ProbeAttempt: Sendable {
    package static let timedOut = ProbeOutcome.failure(reason: .timedOut, systemErrorCode: nil)
    /// Итог отменённой и не допущенной к соединению проверки.
    package static let cancelled = ProbeOutcome.failure(reason: .connectionFailed, systemErrorCode: nil)

    private struct State {
        var outcome: ProbeOutcome?
        var continuation: CheckedContinuation<ProbeOutcome, Never>?
        /// Соединение начато: его нужно закрыть.
        var isStarted = false
        /// Обработчик окончания завершён: итог можно выдавать.
        var isDelivered = false
    }

    private let state = Mutex(State())
    /// Срок проверки на шкале `now`.
    private let deadline: MonotonicInstant
    private let now: @Sendable () -> MonotonicInstant
    /// Вызывается один раз, когда итог задан; `wasStarted` — было ли начато соединение.
    private let onFinish: @Sendable (_ wasStarted: Bool) -> Void

    /// Выдаёт итог ожидающему. В приложении — возобновление его задачи; тест
    /// подставляет своё, чтобы видеть сам момент выдачи.
    private let deliver: @Sendable (CheckedContinuation<ProbeOutcome, Never>, ProbeOutcome) -> Void

    package init(
        deadline: MonotonicInstant, now: @escaping @Sendable () -> MonotonicInstant,
        onFinish: @escaping @Sendable (_ wasStarted: Bool) -> Void = { _ in },
        deliver: @escaping @Sendable (CheckedContinuation<ProbeOutcome, Never>, ProbeOutcome) -> Void = { $0.resume(returning: $1) }
    ) {
        self.deadline = deadline
        self.now = now
        self.onFinish = onFinish
        self.deliver = deliver
    }

    /// Итог проверки; `nil`, пока она идёт.
    package var outcome: ProbeOutcome? { state.withLock { $0.outcome } }

    /// Начинает соединение через допуск `permit`, если итог ещё не задан,
    /// задача не отменена и срок не прошёл; иначе проверка оканчивается без
    /// соединения. Вызывается из задачи проверки. Признак её отмены и время
    /// читаются непосредственно перед стартом, когда взяты обе блокировки —
    /// эта и блокировка допуска: ожидание второй могло занять время, а отмена,
    /// чей обработчик ещё не получил исполнения, уже должна быть учтена. Срок
    /// сверяется по тому же чтению часов, по которому допуск сверил границу
    /// стартового окна; свои часы читаются, только если у допуска часов нет.
    package func begin(permit: CheckPermit, _ start: () -> Void) {
        let ended = state.withLock { state -> ProbeOutcome? in
            guard state.outcome == nil else { return nil }
            // Без допуска — он отозван либо стартовое окно кончилось — запрос не уходит.
            var refusal = Self.cancelled
            var isStarted = false
            _ = permit.admit { admittedAt in
                if Task.isCancelled { return }
                if (admittedAt ?? now()) >= deadline {
                    refusal = Self.timedOut
                    return
                }
                start()
                isStarted = true
            }
            if isStarted {
                state.isStarted = true
            } else {
                state.outcome = refusal
            }
            return state.outcome
        }
        if let ended { deliver(ended, wasStarted: false) }
    }

    /// Ожидание итога. Итог выдаётся, когда обработчик окончания завершён:
    /// ожидающий, пришедший между выбором итога и концом обработчика, ждёт.
    package func wait(_ continuation: CheckedContinuation<ProbeOutcome, Never>) {
        let ready = state.withLock { state -> ProbeOutcome? in
            guard state.isDelivered else {
                state.continuation = continuation
                return nil
            }
            return state.outcome
        }
        if let ready { deliver(continuation, ready) }
    }

    /// Задаёт итог, если его ещё нет. На сроке и позже итог — тайм-аут.
    package func finish(_ outcome: ProbeOutcome) {
        let chosen = state.withLock { state -> (outcome: ProbeOutcome, wasStarted: Bool)? in
            guard state.outcome == nil else { return nil }
            let chosen = now() >= deadline ? Self.timedOut : outcome
            state.outcome = chosen
            return (chosen, state.isStarted)
        }
        if let chosen { deliver(chosen.outcome, wasStarted: chosen.wasStarted) }
    }

    /// Итог выбран; выдача — отдельный шаг: сначала обработчик окончания —
    /// начатое соединение при этом закрывается, — затем ожидающий получает итог.
    private func deliver(_ outcome: ProbeOutcome, wasStarted: Bool) {
        onFinish(wasStarted)
        let waiting = state.withLock { state -> CheckedContinuation<ProbeOutcome, Never>? in
            state.isDelivered = true
            defer { state.continuation = nil }
            return state.continuation
        }
        if let waiting { deliver(waiting, outcome) }
    }
}

extension ProbeAttempt: StoredStateReporting {
    /// Итог проверки, ожидание итога, признаки начатого соединения и выданного итога (R-19): по одному значению.
    package var storedState: [(name: String, value: Any)] {
        state.withLock {
            [
                ("outcome", $0.outcome as Any), ("continuation", $0.continuation as Any), ("isStarted", $0.isStarted),
                ("isDelivered", $0.isDelivered),
            ]
        }
    }
}
