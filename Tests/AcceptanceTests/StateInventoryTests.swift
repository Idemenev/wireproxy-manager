import AppKit
import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxyManagerApp
import WireproxySystem

/// Обход состояния приложения на границах событий (R-19, SC-023): каждое
/// хранимое значение есть в описи data-model.md, размеры коллекций — в её
/// границах. Корень состояния приложения — делегат приложения: от него обход
/// идёт к композиции, значку с меню и окну настроек. Супервизор — актор,
/// поэтому обходится отдельно, внутри своего исполнителя, вместе с
/// компонентами, до которых от него можно дойти: привязка экземпляра, отмена
/// запуска, предварительная проверка, подписка на завершение восстановленного
/// процесса. Сценарий охватывает запуск, остановку, сбой, восстановление и
/// выход — и точки внутри операций: `Starting`, `Stopping` и ожидающий выход.
/// Дополняется при сборке следующих историй.
///
/// Чего обход не видит: значений внутри замыканий и на стеке идущей операции.
/// По R-19 их сверяют вручную; результат — в measurements/interim.md.
@Suite struct StateInventoryTests {
    typealias Stand = AcceptanceStand

    /// Строки описи data-model.md, раздел «В памяти».
    enum Row: Sendable {
        /// «Состояние процесса и последняя ошибка операции».
        case processState
        /// Та же строка описи: служебное значение — координирует идущую операцию
        /// либо удерживает системный ресурс. Назначение и граница каждого — в `operationValues`.
        case operation
        /// «Audit token управляемого процесса».
        case token
        /// «Настройки»: порт хранилища; сами значения лежат в `UserDefaults`.
        case settings
        /// Зависимость: порт, функция, очередь либо постоянный параметр. Данных о работе приложения не хранит.
        case dependency
        /// Компонент с собственным состоянием: описан в описи как отдельный тип и обходится по ней.
        case component
        /// Объект AppKit: показывает значения, названные в описи («Отображение»); своих данных приложения не хранит.
        case interface
        /// Актор: обходится отдельно, внутри своего исполнителя.
        case actor
        /// «Буфер чтения вывода процесса»: одна датаграмма до обработки, используется повторно.
        case outputBuffer
        /// «Состояние соединения по каждому прокси»: по одному значению на прокси.
        case connectivity
        /// «Текущая проверка, метка поколения и расписание»: одна проверка, одна метка, одно расписание.
        case schedule
        /// «Учётные данные прокси работающего экземпляра» и его адреса: по паре значений на прокси.
        case proxyParameters
        /// Объекты AppKit списком: строки меню.
        case interfaceList
        /// «Состояние хранилища логов»: одно значение, определяется при запуске приложения.
        case logStorage
        /// «Буфер окна логов»: последние 500 записей; только при открытом окне.
        case logWindow
        /// «Показатели процесса»: последний и предыдущий замер; только при открытом меню.
        case metrics
    }

    /// Граница строки «Буфер чтения вывода процесса», байт.
    static let outputBufferLimit = 131_072

    /// Опись: тип с хранимым состоянием — свойство — строка описи.
    static let inventory: [String: [String: Row]] = [
        // Корень состояния приложения, композиция и интерфейс.
        "AppDelegate": ["composition": .component],
        "Composition": [
            // Копия последнего состояния, опубликованного супервизором: по ней строится меню.
            "status": .processState,
            "quitRequestedByUser": .operation, "startup": .operation,
            "instanceLock": .component, "statusItem": .component, "settingsWindow": .component,
            "logStore": .component, "logFeed": .component, "logWindow": .component, "metrics": .component,
            "supervisor": .actor, "settingsStore": .settings,
            // Копия состояний соединения, опубликованных планировщиком: по ней строятся строки прокси.
            "connectivity": .connectivity, "scheduler": .actor, "wakeObserver": .component,
        ],
        "WakeObserver": ["subscription": .dependency],
        // Планировщик проверок соединения: обходится внутри своего исполнителя.
        "CheckScheduler": [
            "proxies": .connectivity, "schedule": .schedule, "run": .schedule, "outcomes": .schedule,
            "deadlineTimer": .schedule, "nextTimer": .schedule, "windowTimer": .schedule, "nextTrigger": .schedule,
            "retryStep": .schedule, "instance": .schedule, "stoppedInstance": .schedule, "lastStart": .schedule, "gate": .component,
            // Запросы одной проверки и период работы, которым помечены публикации.
            "requests": .schedule, "period": .schedule,
            "endpoints": .proxyParameters, "checkURL": .settings,
            "probe": .dependency, "clock": .dependency, "logStore": .dependency, "onChange": .dependency, "observe": .dependency,
        ],
        "FileInstanceLock": ["descriptor": .operation, "directory": .dependency, "openLockFile": .dependency],
        "StatusItemController": ["item": .interface, "actions": .dependency, "items": .component, "proxyItems": .interfaceList],
        "MenuItems": [
            "menu": .interface, "status": .interface, "notice": .interface, "hint": .interface, "proxiesStart": .interface,
            "start": .interface, "stop": .interface, "restart": .interface, "checkNow": .interface, "viewLogs": .interface,
            "settings": .interface, "quit": .interface, "metricsStart": .interface, "metrics": .interface,
        ],
        // Показатели процесса (история 4): только при открытом меню.
        "MetricsSession": [
            "reader": .dependency, "inspector": .dependency, "clock": .dependency, "deliver": .dependency, "onChange": .dependency,
            "isOpen": .operation, "target": .operation, "timer": .operation, "deadline": .operation,
            "previous": .metrics, "snapshot": .metrics,
        ],
        // Логи (история 3): хранилище, новые записи для открытого окна, окно.
        "SegmentedLogStore": [
            "state": .logStorage, "isWritable": .logStorage, "directory": .operation, "segments": .operation, "current": .operation,
            "isStopped": .operation, "onChange": .dependency, "files": .dependency,
        ],
        "LogFeed": [
            "isOpen": .operation, "through": .operation, "isStale": .operation, "records": .operation,
            "isScheduled": .operation, "deliver": .dependency,
        ],
        "LogWindowController": ["store": .dependency, "feed": .dependency, "model": .logWindow, "view": .component],
        "LogWindowView": ["statusLine": .interface, "text": .interface, "scroll": .interface],
        "LogPipeline": ["store": .dependency, "state": .logStorage, "clock": .dependency, "assembler": .operation],
        "QueuedLogStore": ["store": .dependency, "queue": .dependency, "pending": .operation],
        "SettingsWindowController": ["store": .settings, "onChange": .dependency, "view": .component],
        "SettingsView": ["binary": .component, "configuration": .component, "checkURL": .interface, "checkURLMessage": .interface],
        "PathRow": ["label": .interface, "path": .interface, "button": .interface],
        // Супервизор и компоненты, до которых от него можно дойти.
        "Supervisor": [
            "status": .processState,
            "commandInFlight": .operation, "deliveredSignals": .operation, "stateAfterStop": .operation,
            "isQuitting": .operation, "earlyTermination": .operation, "launchingMarker": .operation,
            "stopWaiter": .operation, "stopTimers": .operation, "cancellation": .operation,
            "idleWaiter": .operation, "quitStop": .operation, "quitGranted": .operation, "exitSubscription": .operation,
            // Экземпляр под управлением: маркер запуска и токен.
            "binding": .token,
            "settings": .settings,
            "recovery": .dependency, "makeSequence": .dependency, "sender": .dependency, "inspector": .dependency,
            "preflight": .dependency, "logStore": .dependency, "clock": .dependency, "makeMarker": .dependency,
            "makeOutput": .dependency, "onChange": .dependency, "work": .dependency,
        ],
        "InstanceBinding": ["marker": .token, "token": .token, "store": .dependency],
        "LaunchCancellation": ["cancelled": .operation],
        "SystemPreflightRunner": [
            "busy": .operation, "current": .operation, "timeLimit": .dependency, "inspector": .dependency, "sender": .dependency,
        ],
        "ProcessExitMonitor": ["finished": .operation, "source": .dependency, "onExit": .dependency],
        "SystemTimer": ["source": .dependency],
        // Компоненты, которые живут в замыканиях и на стеке операций: обходятся сами по себе.
        "DeferredTermination": ["isReleased": .operation, "held": .operation, "handler": .dependency],
        "ProbeAttempt": [
            "outcome": .operation, "continuation": .operation, "isStarted": .operation, "isDelivered": .operation,
            "deadline": .operation, "now": .dependency, "onFinish": .dependency, "deliver": .dependency,
        ],
        "CheckGate": [
            "pending": .operation, "wasInterrupted": .operation, "running": .operation, "runningSince": .operation,
            "period": .operation, "permit": .operation, "startNotAfter": .operation, "isWakePending": .operation,
            "isPreparingRestart": .operation, "clock": .dependency,
        ],
        "OutputReader": [
            "started": .operation, "finished": .operation, "drainBuffer": .outputBuffer,
            "descriptor": .dependency, "datagramLimit": .dependency, "consumer": .dependency, "queue": .dependency,
            "source": .dependency,
        ],
        "Recovery": [
            "recordStore": .dependency, "inspector": .dependency, "exitWatcher": .dependency, "currentUserID": .dependency,
            "pause": .dependency,
        ],
    ]

    /// Запасной способ R-19: типы, чьи значения хранятся за `Mutex`, и поля,
    /// которые каждый из них обязан назвать в `storedState`, — ровно эти.
    static let snapshots: [String: Set<String>] = [
        "LaunchCancellation": ["cancelled"],
        "DeferredTermination": ["isReleased", "held"],
        "SystemPreflightRunner": ["busy", "current"],
        "ProcessExitMonitor": ["finished"],
        "OutputReader": ["started", "finished"],
        "FileInstanceLock": ["descriptor"],
        "ProbeAttempt": ["outcome", "continuation", "isStarted", "isDelivered"],
        "CheckGate": [
            "pending", "wasInterrupted", "running", "runningSince", "period", "permit", "startNotAfter", "isWakePending", "isPreparingRestart",
        ],
        "SegmentedLogStore": ["segments", "current", "isStopped"],
        "LogPipeline": ["assembler"],
        "QueuedLogStore": ["pending"],
        "LogFeed": ["isOpen", "through", "isStale", "records", "isScheduled"],
    ]

    /// Служебное значение текущей операции: зачем хранится и в каких границах.
    struct OperationValue: Sendable {
        var purpose: String
        var bound: String
        /// Наибольшее число элементов, если значение — коллекция.
        var limit: Int?
    }

    /// Служебные значения текущей операции. Данных о работе пользователя,
    /// счётчиков и идентификаторов среди них нет: каждое координирует одну
    /// идущую команду и снимается с её окончанием либо с завершением экземпляра.
    static let operationValues: [String: OperationValue] = [
        "Supervisor.commandInFlight": .init(
            purpose: "идёт команда: остальные команды отклоняются (FR-011)", bound: "одно значение"),
        "Supervisor.deliveredSignals": .init(
            purpose: "сигналы остановки, доставленные экземпляру: по ним позднее завершение — остановка либо сбой (FR-053, FR-021)",
            bound: "не больше двух — `SIGINT` и `SIGKILL`; до завершения экземпляра", limit: 2),
        "Supervisor.stateAfterStop": .init(
            purpose: "состояние после успешной остановки: `Stopped` либо `Starting` при перезапуске", bound: "одно значение"),
        "Supervisor.isQuitting": .init(purpose: "готовится выход: новые команды не принимаются (FR-066)", bound: "одно значение"),
        "Supervisor.quitGranted": .init(
            purpose: "завершение запросила система: согласие будет дано, запрет команд не снимается (FR-059)",
            bound: "одно значение; до завершения приложения"),
        "Supervisor.earlyTermination": .init(
            purpose: "причина завершения процесса, пришедшая раньше итога его запуска", bound: "одно значение; до итога запуска"),
        "Supervisor.launchingMarker": .init(
            purpose: "маркер запуска, итог которого ещё не получен", bound: "одно значение; на время запуска"),
        "Supervisor.stopWaiter": .init(purpose: "ожидание исхода остановки", bound: "одно значение; на время остановки"),
        "Supervisor.stopTimers": .init(
            purpose: "таймеры принудительного завершения и предела остановки (FR-009)",
            bound: "не больше двух; на время остановки", limit: 2),
        "Supervisor.cancellation": .init(
            purpose: "признак отмены ожидающего запуска текущей команды (FR-066)", bound: "одно значение; на время команды"),
        "Supervisor.idleWaiter": .init(
            purpose: "остановка при выходе ждёт конца идущей команды", bound: "одно значение; до конца команды"),
        "Supervisor.quitStop": .init(
            purpose: "остановка при выходе и её результат — общий для всех ожидающих запросов выхода",
            bound: "одно значение; на время остановки при выходе"),
        "Supervisor.exitSubscription": .init(
            purpose: "подписка на завершение восстановленного процесса (R-08)",
            bound: "одно значение; только пока восстановленный процесс под управлением"),
        "LaunchCancellation.cancelled": .init(purpose: "ожидающий запуск отменён выходом из приложения", bound: "одно значение"),
        "SystemPreflightRunner.busy": .init(
            purpose: "процесс предварительной проверки запущен, и его завершение ещё не подтверждено", bound: "одно значение"),
        "SystemPreflightRunner.current": .init(
            purpose: "audit token идущего процесса проверки: по нему проверка завершается при отмене и тайм-ауте (R-08)",
            bound: "одно значение; только пока процесс проверки работает"),
        "ProcessExitMonitor.finished": .init(purpose: "событие завершения доставлено либо подписка снята", bound: "одно значение"),
        "DeferredTermination.isReleased": .init(
            purpose: "операция над экземпляром окончена: события завершения передаются сразу", bound: "одно значение"),
        "DeferredTermination.held": .init(
            purpose: "событие завершения, удержанное до конца запуска либо взятия процесса под управление",
            bound: "одно значение; до конца операции"),
        "ProbeAttempt.outcome": .init(
            purpose: "итог одной проверки: задаётся один раз — ответом, ошибкой, сроком либо отменой", bound: "одно значение; до конца проверки"),
        "ProbeAttempt.continuation": .init(purpose: "ожидание итога одной проверки", bound: "одно значение; до конца проверки"),
        "ProbeAttempt.isStarted": .init(
            purpose: "соединение проверки начато: при задании итога его нужно закрыть", bound: "одно значение; до конца проверки"),
        "ProbeAttempt.isDelivered": .init(
            purpose: "обработчик окончания проверки завершён: итог можно выдать ожидающему", bound: "одно значение; до конца проверки"),
        "ProbeAttempt.deadline": .init(purpose: "срок одной проверки: сверяется при выборе итога и при старте соединения", bound: "одно значение; до конца проверки"),
        "CheckGate.pending": .init(
            purpose: "последнее опубликованное супервизором состояние, ещё не применённое планировщиком",
            bound: "одно значение; до применения планировщиком"),
        "CheckGate.wasInterrupted": .init(
            purpose: "с прошлого применения процесс выходил из Running либо сменился экземпляр", bound: "одно значение"),
        "CheckGate.running": .init(
            purpose: "маркер запуска работающего экземпляра по последнему состоянию супервизора", bound: "одно значение"),
        "CheckGate.runningSince": .init(
            purpose: "момент, когда записан вход работающего экземпляра в Running: от него считается стартовое окно",
            bound: "одно значение; пока экземпляр в Running"),
        "CheckGate.period": .init(
            purpose: "период работы: метка, заменяемая при каждом входе в Running и выходе из него; ею помечены публикации",
            bound: "одно значение; не счётчик"),
        "CheckGate.permit": .init(
            purpose: "проверка, допущенная к соединениям и к результату; отзывается записью состояния супервизора",
            bound: "одно значение; до конца проверки"),
        "CheckGate.startNotAfter": .init(
            purpose: "конец стартового окна для допущенной стартовой проверки, к которой не присоединилась ручная",
            bound: "одно значение; до конца проверки"),
        "CheckGate.isPreparingRestart": .init(
            purpose: "по последнему состоянию идёт подготовка перезапуска: ручная команда Check Now не принимается (FR-011)",
            bound: "одно значение"),
        "CheckGate.isWakePending": .init(
            purpose: "задача применения состояния в планировщике создана и ещё не начата: вторая не создаётся",
            bound: "одно значение"),
        "OutputReader.started": .init(purpose: "чтение вывода процесса начато", bound: "одно значение"),
        "OutputReader.finished": .init(purpose: "чтение вывода окончено, сокет закрыт", bound: "одно значение"),
        "FileInstanceLock.descriptor": .init(
            purpose: "дескриптор файла удерживаемой блокировки единственного экземпляра (R-09)",
            bound: "одно значение; до конца работы приложения"),
        "SegmentedLogStore.directory": .init(
            purpose: "дескриптор проверенного каталога `Logs/`: сегменты создаются и читаются относительно него (R-14)",
            bound: "одно значение; до конца работы приложения"),
        "SegmentedLogStore.segments": .init(
            purpose: "номера и размеры сегментов на диске: по ним соблюдаются пределы FR-035", bound: "не больше 11 сегментов",
            limit: 11),
        "SegmentedLogStore.isStopped": .init(
            purpose: "часть записи не убрана из сегмента: учёт размера недостоверен, запись выключена до следующего запуска",
            bound: "одно значение"),
        "SegmentedLogStore.current": .init(
            purpose: "дескриптор последнего сегмента, открытого для дописывания", bound: "одно значение"),
        "LogPipeline.assembler": .init(
            purpose: "«Буфер сборки строки»: незавершённая строка вывода и признак пропуска (R-14)",
            bound: "65 536 байт; пока процесс работает"),
        "QueuedLogStore.pending": .init(
            purpose: "длина очереди записей приложения, переданных и ещё не записанных; не счётчик событий",
            bound: "не больше 64 сообщений; при работающем диске — ноль"),
        "LogFeed.isOpen": .init(purpose: "окно логов открыто: новые записи передаются ему", bound: "одно значение"),
        "LogFeed.through": .init(
            purpose: "конец хранилища на момент снимка окна: записи до него уже показаны",
            bound: "одно значение; только при открытом окне"),
        "LogFeed.isStale": .init(
            purpose: "сегменты удалены после снимка окна: окно берёт снимок заново", bound: "одно значение; только при открытом окне"),
        "LogFeed.records": .init(
            purpose: "«Буфер окна логов»: новые записи до ближайшего обновления окна", bound: "до 500 записей; только при открытом окне",
            limit: 500),
        "LogFeed.isScheduled": .init(
            purpose: "обновление окна уже поставлено в главную очередь: второе не ставится", bound: "одно значение"),
        "MetricsSession.isOpen": .init(purpose: "меню значка открыто: только тогда собираются показатели (FR-031)", bound: "одно значение"),
        "MetricsSession.target": .init(
            purpose: "PID, маркер и время старта экземпляра, показатели которого собираются",
            bound: "одно значение; только при открытом меню"),
        "MetricsSession.timer": .init(purpose: "таймер следующего замера", bound: "одно значение; только при открытом меню"),
        "MetricsSession.deadline": .init(
            purpose: "срок следующего замера: устаревшее срабатывание пропускается", bound: "одно значение; только при открытом меню"),
        "Composition.quitRequestedByUser": .init(
            purpose: "выход запрошен командой Quit, а не системой (R-21)",
            bound: "одно значение; выставляется и снимается при обработке одной команды Quit"),
        "Composition.startup": .init(
            purpose: "команда Start, поставленная сборкой: восстановление управления и автоматический запуск (FR-001 003)",
            bound: "одна задача на запуск приложения; после конца хранит только итог команды"),
    ]

    /// Системные дескрипторы ожидания: данных приложения не содержат и не обходятся.
    static let handles = ["CheckedContinuation<", "Task<"]

    /// Границы размеров коллекций по концу пути. Сценарий использует конфигурацию с одним прокси.
    static let bounds: [(suffix: String, limit: Int)] = [
        // Адреса и прокси работающего экземпляра: по числу локальных сервисов конфигурации.
        (".listeners", 1), (".proxies", 1),
        // Слова audit token.
        (".words", 8),
        // Адреса в сообщении о занятых адресах.
        (".proxyAddressUnavailable", 1),
        ("stopTimers", 2), ("deliveredSignals", 2),
        // Планировщик: по значению на прокси; стенд использует конфигурацию с одним прокси.
        ("proxies", 1), ("endpoints", 1), ("outcomes", 1), ("requests", 1), (".lastResult", 1),
        // Строки меню: строка и пояснение на прокси.
        ("proxyItems", 2),
        // Логи: сегменты хранилища; записи окна и записи до обновления окна.
        ("segments", 11), ("records", 500),
        // Байты незавершённой строки и текста записи: не больше предела записи (FR-035, R-14).
        ("pending.bytes", LineAssembler.limit), ("text.bytes", LogRecord.limit),
    ]

    /// Итог обхода в одной точке сценария.
    struct Report: Sendable, Equatable {
        var issues: [String] = []
        /// Хранимые значения по путям: `true`, если значение есть, а не `nil`.
        var present: [String: Bool] = [:]
        /// Логические значения по путям.
        var flags: [String: Bool] = [:]
        /// Коллекции по путям: число элементов.
        var collections: [String: Int] = [:]
        /// Числовые значения по путям — для теста повторения (T148): в сравнение
        /// отчётов не входят, там значения времени и PID законно различаются.
        var numbers: [String: Double] = [:]

        static func == (left: Report, right: Report) -> Bool {
            left.issues == right.issues && left.present == right.present && left.flags == right.flags
                && left.collections == right.collections
        }

        /// Без перечня сегментов хранилища логов: он отражает файлы на диске,
        /// которые растут записями лога, предусмотренными спецификацией (FR-033),
        /// в пределах FR-035; граница проверяется отдельно (`bounds`).
        var excludingLogSegments: Report {
            var report = self
            // Хранилище бывает и за очередью записей приложения: `logStore.store.segments`.
            report.collections = collections.filter { !($0.key.hasPrefix("logStore") || $0.key.contains(".logStore")) || !$0.key.hasSuffix(".segments") }
            return report
        }
    }

    static func typeName(_ value: Any) -> String { String(describing: type(of: value)) }

    /// Значение без обёртки `Optional`; `nil`, если значения нет.
    static func unwrapped(_ value: Any) -> Any? {
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional else { return value }
        return mirror.children.first.flatMap { unwrapped($0.value) }
    }

    /// Хранимые значения объекта: отражение языка, а для значений за `Mutex`,
    /// которых оно не видит, — запасной способ R-19. Снимок `storedState`
    /// привязан к типу: он называет ровно поля из `snapshots`.
    static func storedValues(of value: Any, into report: inout Report) -> [(name: String, value: Any)] {
        let type = typeName(value)
        let mirrored = Mirror(reflecting: value).children.compactMap { child in child.label.map { (name: $0, value: child.value) } }
            .filter { !$0.name.hasPrefix("$") }
        // Значение за `Mutex` отражение показывает только по имени свойства: вместо значения — пустой кортеж.
        let hidden = mirrored.filter { $0.value is Void }
        var stored = mirrored.filter { !($0.value is Void) }
        let reported = (value as? any StoredStateReporting)?.storedState
        if let expected = snapshots[type] {
            if Set((reported ?? []).map(\.name)) != expected {
                report.issues.append(
                    "snapshot of '\(type)' names \((reported ?? []).map(\.name).sorted()), the inventory expects \(expected.sorted())")
            }
        } else if !hidden.isEmpty || reported != nil {
            report.issues.append("type '\(type)' keeps values behind a Mutex and is not among the snapshots of the inventory")
        }
        stored += reported ?? []
        return stored
    }

    /// Обходит тип из описи: каждое хранимое значение должно быть в ней названо.
    static func visit(_ value: Any, path: String, into report: inout Report) {
        let type = typeName(value)
        guard let known = inventory[type] else {
            report.issues.append("type '\(type)' at '\(path)' is not in the inventory")
            return
        }
        let stored = storedValues(of: value, into: &report)
        for (name, child) in stored {
            let childPath = path.isEmpty ? name : path + "." + name
            guard let row = known[name] else {
                report.issues.append("stored value '\(type).\(name)' is not in the inventory")
                continue
            }
            switch row {
            case .settings, .actor:
                continue
            case .dependency:
                // Зависимость с собственным состоянием описана как отдельный тип.
                if let inner = unwrapped(child), inventory[typeName(inner)] != nil { visit(inner, path: childPath, into: &report) }
            case .component:
                report.present[childPath] = unwrapped(child) != nil
                if let inner = unwrapped(child) { visit(inner, path: childPath, into: &report) }
            case .interface:
                // Объектом интерфейса может быть только объект AppKit.
                if let inner = unwrapped(child), !(inner is NSObject) || !typeName(inner).hasPrefix("NS") {
                    report.issues.append("'\(type).\(name)' holds '\(typeName(inner))', which is not an AppKit object")
                }
            case .interfaceList:
                let list = (unwrapped(child) as? [Any]) ?? []
                report.collections[childPath] = list.count
                if !list.allSatisfy({ $0 is NSObject && typeName($0).hasPrefix("NS") }) {
                    report.issues.append("'\(type).\(name)' holds values that are not AppKit objects")
                }
            case .outputBuffer:
                if let buffer = child as? UnsafeMutableRawBufferPointer, buffer.count > outputBufferLimit {
                    report.issues.append("'\(type).\(name)' holds \(buffer.count) bytes, the bound is \(outputBufferLimit)")
                }
            case .operation, .processState, .token, .connectivity, .schedule, .proxyParameters, .logStorage, .logWindow, .metrics:
                if row == .operation, operationValues["\(type).\(name)"] == nil {
                    report.issues.append("operation value '\(type).\(name)' has no stated purpose and bound")
                }
                // «Буфер сборки строки»: не больше 65 536 байт (data-model.md).
                if let assembler = unwrapped(child) as? LineAssembler, assembler.pending.count > LineAssembler.limit {
                    report.issues.append("'\(type).\(name)' holds \(assembler.pending.count) bytes, the bound is \(LineAssembler.limit)")
                }
                report.present[childPath] = unwrapped(child) != nil
                descend(child, path: childPath, depth: 0, into: &report)
            }
        }
        for expected in known.keys where !stored.contains(where: { $0.name == expected }) {
            report.issues.append("inventory names '\(type).\(expected)', which is not stored")
        }
    }

    /// Типы моментов времени: при постоянном темпе событий они растут линейно
    /// с их числом, но счётчиками событий не являются (тест повторения).
    static let timeTypes: Set<String> = ["ProcessStartTime", "MonotonicInstant", "Date", "Instant"]

    /// Число из целого либо дробного значения; иначе `nil`.
    static func numericValue(_ value: Any) -> Double? {
        switch value {
        case let number as Int: Double(number)
        case let number as Int32: Double(number)
        case let number as Int64: Double(number)
        case let number as UInt: Double(number)
        case let number as UInt16: Double(number)
        case let number as UInt32: Double(number)
        case let number as UInt64: Double(number)
        case let number as Double: number
        default: nil
        }
    }

    /// Обходит значение: коллекции учитываются с размерами, типы из описи — по описи.
    static func descend(_ value: Any, path: String, depth: Int, into report: inout Report) {
        guard let value = unwrapped(value) else { return }
        let type = typeName(value)
        if inventory[type] != nil {
            visit(value, path: path, into: &report)
            return
        }
        if handles.contains(where: type.hasPrefix) { return }
        if let flag = value as? Bool { report.flags[path] = flag }
        // Моменты времени растут со временем, а не с числом событий: в поиск счётчиков они не идут.
        if timeTypes.contains(type) { return }
        if let number = numericValue(value) { report.numbers[path] = number }
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .class {
            // Объект с собственным состоянием должен быть описан.
            report.issues.append("object of type '\(type)' at '\(path)' is not in the inventory")
            return
        }
        let isCollection = mirror.displayStyle == .collection || mirror.displayStyle == .dictionary || mirror.displayStyle == .set
        if isCollection { report.collections[path] = max(report.collections[path] ?? 0, mirror.children.count) }
        guard depth < 16 else { return }
        for child in mirror.children {
            let step = isCollection ? "" : "." + (child.label ?? "_")
            descend(child.value, path: path + step, depth: depth + 1, into: &report)
        }
    }

    /// Обход состояния супервизора; выполняется внутри актора.
    static func report(_ supervisor: Supervisor) async -> Report {
        await supervisor.inspectState { supervisor in report(of: supervisor) }
    }

    /// Обход от одного объекта с проверкой границ коллекций.
    static func report(of root: Any) -> Report {
        var report = Report()
        visit(root, path: "", into: &report)
        for (path, count) in report.collections {
            guard let bound = bounds.first(where: { path.hasSuffix($0.suffix) }) else {
                report.issues.append("collection '\(path)' has no bound in the inventory")
                continue
            }
            if count > bound.limit {
                report.issues.append("collection '\(path)' holds \(count) elements, the bound is \(bound.limit)")
            }
        }
        return report
    }

    /// Обход состояния планировщика проверок; выполняется внутри актора.
    @discardableResult
    static func inspect(_ scheduler: CheckScheduler, at point: String) async -> Report {
        let report = await scheduler.inspectState { scheduler in report(of: scheduler) }
        for issue in report.issues { Issue.record("\(issue) (at \(point))") }
        #expect(report.present.count >= 10, "only \(report.present.count) stored values of the scheduler were found at \(point)")
        return report
    }

    /// Обход от объекта вне актора: компоненты и объекты интерфейса.
    @discardableResult
    static func inspect(object root: Any, at point: String) -> Report {
        let report = report(of: root)
        for issue in report.issues { Issue.record("\(issue) (at \(point))") }
        return report
    }

    /// Проверяет состояние в одной точке сценария.
    @discardableResult
    static func inspect(_ supervisor: Supervisor, at point: String) async -> Report {
        let report = await report(supervisor)
        for issue in report.issues { Issue.record("\(issue) (at \(point))") }
        // Отражение даёт перечень хранимых свойств актора; иначе обход ничего бы не проверил.
        #expect(report.present.count >= 12, "only \(report.present.count) stored values were found at \(point)")
        return report
    }

    // MARK: - Опись

    @Test func everyOperationValueHasAPurposeAndABound() {
        let named = Set(Self.inventory.flatMap { type, properties in properties.filter { $0.value == .operation }.map { "\(type).\($0.key)" } })
        #expect(named == Set(Self.operationValues.keys))
        for (name, value) in Self.operationValues {
            #expect(!value.purpose.isEmpty && !value.bound.isEmpty, "operation value '\(name)' has no purpose or bound")
        }
        // Граница коллекции в описи и проверяемая граница совпадают.
        for (name, value) in Self.operationValues {
            guard let limit = value.limit else { continue }
            let property = String(name.split(separator: ".").last ?? "")
            #expect(Self.bounds.first { $0.suffix == property }?.limit == limit)
        }
    }

    // MARK: - Сценарий

    @Test func everyStoredValueIsInTheInventoryAtEveryPointOfTheScenario() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        let supervisor = stand.supervisor
        await Self.inspect(supervisor, at: "launch of the application")

        await supervisor.recover()
        await Self.inspect(supervisor, at: "recovery")

        // Точка `Starting`: идёт предварительная проверка.
        try stand.fake.writeControl(#"{"check": {"hang": true}}"#)
        let starting = Task { await supervisor.start() }
        #expect(
            await stand.eventually {
                let report = await Self.report(supervisor)
                return report.flags["preflight.busy"] == true && report.present["preflight.current"] == true
            })
        let atStarting = await Self.inspect(supervisor, at: "Starting")
        #expect(await stand.status.process == .starting)
        #expect(atStarting.flags["commandInFlight"] == true)
        #expect(atStarting.flags["cancellation.cancelled"] == false)
        #expect(atStarting.present["launchingMarker"] == true)
        #expect(atStarting.present["binding.marker"] == true)
        #expect(atStarting.present["binding.token"] == false)
        // Процесс проверки завершён извне: запуск отклонён.
        let check = try #require(try stand.fake.waitForJournal(count: 1).first)
        TestProcessSignals.system.terminate(try TestProcessSignals.system.token(check.pid))
        _ = await starting.value
        #expect(await stand.status.process == .stopped)
        let refused = await Self.inspect(supervisor, at: "refused Start")
        #expect(refused.flags["preflight.busy"] == false)
        #expect(refused.present["preflight.current"] == false)
        #expect(refused.present["cancellation"] == false)
        try stand.fake.writeControl("{}")

        _ = await supervisor.start()
        #expect(await stand.status.process == .running)
        let running = await Self.inspect(supervisor, at: "Start")
        #expect(running.present["binding.token"] == true)

        _ = await supervisor.stop()
        #expect(await stand.status.process == .stopped)
        await Self.inspect(supervisor, at: "Stop")

        // Запуск отклонён: адрес занят.
        let holder = socket(AF_INET, SOCK_STREAM, 0)
        // Сокет закрывается ровно один раз: его номер система может тут же выдать другому сокету.
        var isHolding = true
        defer { if isHolding { close(holder) } }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_port = stand.port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(holder, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try #require(bound == 0 && listen(holder, 1) == 0)
        _ = await supervisor.start()
        #expect(await stand.noticeText()?.hasPrefix("Proxy address unavailable") == true)
        await Self.inspect(supervisor, at: "Start refused for the address")
        close(holder)
        isHolding = false

        // Сбой: процесс завершён сигналом без команды приложения.
        _ = await supervisor.start()
        let crashed = try #require(await stand.status.managed?.token)
        await Self.inspect(supervisor, at: "second Start")
        #expect(TestProcessSignals.system.send(.kill, to: crashed) == .delivered)
        #expect(await stand.reaches(.failed(.signal(SIGKILL))))
        await Self.inspect(supervisor, at: "crash")

        _ = await supervisor.start()
        _ = await supervisor.restart()
        #expect(await stand.status.process == .running)
        await Self.inspect(supervisor, at: "Restart")
        _ = await supervisor.stop()

        // Точка `Stopping`: процесс не реагирует на `SIGINT`, остановка ждёт.
        try stand.fake.writeControl(#"{"run": {"ignoreInterrupt": true}}"#)
        _ = await supervisor.start()
        let stubborn = try #require(await stand.status.managed?.token)
        let stopping = Task { await supervisor.stop() }
        #expect(await stand.reaches(.stopping))
        let atStopping = await Self.inspect(supervisor, at: "Stopping")
        #expect(atStopping.collections["stopTimers"] == 2)
        #expect(atStopping.present["stopWaiter"] == true)
        #expect(atStopping.collections["deliveredSignals"] == 1)

        // Точка «ожидающий выход»: запрос завершения ждёт конца остановки.
        let quitting = Task { await supervisor.prepareToQuit(.user) }
        #expect(await stand.eventually { await Self.report(supervisor).present["idleWaiter"] == true })
        let atQuit = await Self.inspect(supervisor, at: "pending Quit")
        #expect(atQuit.flags["isQuitting"] == true)
        #expect(atQuit.present["quitStop"] == true)
        #expect(atQuit.collections["stopTimers"] == 2)

        // Процесс завершается: остановка и выход заканчиваются, служебные значения сняты.
        #expect(TestProcessSignals.system.send(.kill, to: stubborn) == .delivered)
        #expect(await stopping.value == .accepted)
        #expect(await quitting.value)
        #expect(await stand.status.process == .stopped)
        let afterQuit = await Self.inspect(supervisor, at: "Quit")
        #expect(afterQuit.collections["stopTimers"] == 0)
        #expect(afterQuit.collections["deliveredSignals"] == 0)
        #expect(afterQuit.present["idleWaiter"] == false)
        #expect(afterQuit.present["quitStop"] == false)
        #expect(afterQuit.present["stopWaiter"] == false)
        #expect(afterQuit.present["binding.marker"] == false)
        #expect(afterQuit.present["binding.token"] == false)
    }

    @Test func stateOfAnAdoptedProcessIsInTheInventory() async throws {
        // Приложение после перезапуска берёт работающий процесс под управление.
        let stand = try Stand()
        defer { stand.cleanUp() }
        _ = await stand.supervisor.start()
        #expect(await stand.status.process == .running)
        let relaunched = stand.relaunchedSupervisor()

        await relaunched.recover()

        #expect(await relaunched.status.process == .running)
        let adopted = await Self.inspect(relaunched, at: "adoption")
        #expect(adopted.present["exitSubscription"] == true)
        #expect(adopted.flags["exitSubscription.finished"] == false)
        #expect(adopted.present["binding.token"] == true)

        _ = await relaunched.stop()
        #expect(await relaunched.status.process == .stopped)
        let stopped = await Self.inspect(relaunched, at: "Stop of the adopted process")
        #expect(stopped.present["exitSubscription"] == false)
    }

    @Test func stateAfterManyCyclesMatchesTheStateAfterOne() async throws {
        // Циклы запуска и остановки не накапливают значений: состав состояния не растёт.
        let stand = try Stand()
        defer { stand.cleanUp() }
        _ = await stand.supervisor.start()
        _ = await stand.supervisor.stop()
        let once = await Self.inspect(stand.supervisor, at: "one cycle")
        for _ in 0..<10 {
            _ = await stand.supervisor.start()
            _ = await stand.supervisor.stop()
        }
        let many = await Self.inspect(stand.supervisor, at: "eleven cycles")
        #expect(many == once)
        #expect(stand.statuses.all.last?.process == .stopped)
    }
    // MARK: - Композиция и интерфейс

    /// Значение хранимого свойства по имени — средствами отражения.
    static func stored<Value>(_ name: String, of object: Any, as type: Value.Type = Value.self) -> Value? {
        Mirror(reflecting: object).descendant(name).flatMap(unwrapped) as? Value
    }

    @MainActor
    @Test func ownStateOfTheCompositionAndTheInterfaceIsInTheInventory() async throws {
        // Обход от корневого объекта приложения. Композиция собрана так же, как в
        // приложении, но во временном каталоге и с подставным хранилищем настроек.
        let stand = try Stand()
        defer { stand.cleanUp() }
        let delegate = AppDelegate()
        let composition: Composition = try #require(Self.stored("composition", of: delegate))
        let before = Self.inspect(object: delegate, at: "launch of the application")
        #expect(before.present["composition.statusItem"] == false)
        #expect(before.present["composition.status"] == true)

        // Адрес проверки в тесте — имя, которое не разрешается нигде: наружу запросов нет.
        stand.settings.set("https://check.wpm-test.invalid/generate_204", for: .checkURL)
        // Сборка выполняет Start (003, FR-001). Пути сняты до сборки: процесс
        // запускает команда Start этого теста, как и прежде.
        let paths = (stand.settings.string(for: .binaryPath), stand.settings.string(for: .configPath))
        stand.settings.set(nil, for: .binaryPath)
        stand.settings.set(nil, for: .configPath)
        composition.assemble(directory: stand.directory, store: stand.settings)
        let supervisor: Supervisor = try #require(Self.stored("supervisor", of: composition))
        let scheduler: CheckScheduler = try #require(Self.stored("scheduler", of: composition))
        let assemblyStart: Task<CommandResult, Never> = try #require(Self.stored("startup", of: composition))
        /// Копия состояния в композиции догнала состояние супервизора.
        func shows(_ state: ProcessState) async -> Bool {
            await stand.eventually {
                await MainActor.run { Self.stored("status", of: composition, as: SupervisorStatus.self)?.process == state }
            }
        }
        /// Копия состояний соединения в композиции — такая же, как у планировщика.
        func showsConnectivity(_ expected: @escaping @Sendable ([ConnectivityState]) -> Bool) async -> Bool {
            await stand.eventually {
                let copy = await MainActor.run { Self.stored("connectivity", of: composition, as: ShownConnectivity.self)?.snapshot }
                return await scheduler.connectivity == copy && expected(copy?.proxies.map(\.state) ?? [])
            }
        }
        let assembled = Self.inspect(object: delegate, at: "assembly")
        #expect(assembled.present["composition.statusItem"] == true)
        #expect(assembled.present["composition.statusItem.items"] == true)
        #expect(assembled.present["composition.wakeObserver"] == true)
        #expect(assembled.present["composition.settingsWindow"] == false)
        #expect(assembled.present["composition.instanceLock"] == false)
        #expect(assembled.flags["composition.quitRequestedByUser"] == false)
        // Процесс не работает: одна строка «Connection: Not checked».
        #expect(assembled.collections["composition.statusItem.proxyItems"] == 1)
        await Self.inspect(supervisor, at: "assembly")
        let idle = await Self.inspect(scheduler, at: "assembly")
        #expect(idle.collections["proxies"] == 0 && idle.present["run"] == false && idle.present["nextTimer"] == false)

        // Пути возвращаются после конца Start, поставленного сборкой: без путей он отклонён.
        #expect(await assemblyStart.value == .rejected)
        stand.settings.set(paths.0, for: .binaryPath)
        stand.settings.set(paths.1, for: .configPath)
        #expect(await stand.eventually { await supervisor.start() == .accepted })
        #expect(await shows(.running))
        let running = Self.inspect(object: delegate, at: "Start")
        #expect(running.collections["composition.status.managed.listeners"] == 1)
        // Меню показывает то же состояние.
        let items = try #require(Mirror(reflecting: composition).descendant("statusItem", "some", "items", "some"))
        #expect(Self.stored("status", of: items, as: NSMenuItem.self)?.title == "Process: Running")

        // Меню открыто: показатели собираются; закрыто — ни таймера, ни замеров (FR-030, FR-031).
        let metrics: MetricsSession = try #require(Self.stored("metrics", of: composition))
        let current: SupervisorStatus = try #require(Self.stored("status", of: composition))
        metrics.menuOpened(current)
        #expect(await stand.eventually { await MainActor.run { metrics.snapshot != nil } })
        let menuOpen = Self.inspect(object: delegate, at: "menu opened")
        #expect(menuOpen.present["composition.metrics.timer"] == true)
        #expect(menuOpen.present["composition.metrics.snapshot"] == true)
        #expect(menuOpen.present["composition.metrics.previous"] == true)
        metrics.menuClosed()
        let menuClosed = Self.inspect(object: delegate, at: "menu closed")
        for value in ["timer", "deadline", "target", "previous", "snapshot"] {
            #expect(menuClosed.present["composition.metrics.\(value)"] == false, "\(value)")
        }
        #expect(menuClosed.flags["composition.metrics.isOpen"] == false)

        // Проверки соединения. Прокси заглушки не слушает: стартовая проверка
        // неудачна, её результат запомнен, а в меню — `Checking…` (FR-027).
        #expect(await stand.eventually { await scheduler.schedule.lastResult != nil })
        let startup = await Self.inspect(scheduler, at: "failed startup check")
        #expect(startup.collections["proxies"] == 1 && startup.collections["endpoints"] == 1)
        #expect(startup.collections["schedule.lastResult"] == 1)
        #expect(startup.present["windowTimer"] == true && startup.present["nextTimer"] == true)
        #expect(await showsConnectivity { $0 == [.checking] })
        Self.inspect(object: delegate, at: "Checking…")
        // Check Now: результат ручной проверки публикуется при любом исходе.
        #expect(await stand.eventually { await scheduler.run == nil })
        _ = await scheduler.checkNow()
        #expect(await showsConnectivity { states in states.count == 1 && { if case .unavailable = states[0] { true } else { false } }() })
        let unavailable = Self.inspect(object: delegate, at: "Check Now")
        // Строка прокси и причина под ней.
        #expect(unavailable.collections["composition.statusItem.proxyItems"] == 2)
        await Self.inspect(scheduler, at: "Check Now")
        // Выход из сна и смена адреса проверки: прежний результат устарел.
        await scheduler.systemDidWake()
        #expect(await showsConnectivity { $0 == [.checking] })
        let woken = await Self.inspect(scheduler, at: "wake")
        #expect(woken.present["run"] == false && woken.present["windowTimer"] == false && woken.present["nextTimer"] == true)
        await scheduler.checkURLChanged(try #require(URL(string: "https://check.wpm-test.invalid/other")))
        await Self.inspect(scheduler, at: "check address changed")
        Self.inspect(object: delegate, at: "check address changed")

        // Сбой: процесс завершён без команды приложения.
        let crashed = try #require(await supervisor.status.managed?.token)
        #expect(TestProcessSignals.system.send(.kill, to: crashed) == .delivered)
        #expect(await shows(.failed(.signal(SIGKILL))))
        let failed = Self.inspect(object: delegate, at: "crash")
        #expect(failed.collections["composition.status.managed.listeners"] == nil)
        // Процесса нет: состояния соединения нет, таймеров расписания нет.
        #expect(await showsConnectivity { $0.isEmpty })
        let afterCrash = await Self.inspect(scheduler, at: "crash")
        #expect(afterCrash.excludingLogSegments == idle.excludingLogSegments)

        _ = await supervisor.start()
        #expect(await shows(.running))
        _ = await supervisor.restart()
        Self.inspect(object: delegate, at: "Restart")
        _ = await supervisor.stop()
        #expect(await shows(.stopped))
        #expect(await showsConnectivity { $0.isEmpty })
        let stopped = Self.inspect(object: delegate, at: "Stop")
        await Self.inspect(supervisor, at: "Stop")
        // Циклы не добавляют значений: состав тот же, что сразу после сборки.
        #expect(stopped.present.keys.sorted() == assembled.present.keys.sorted())
        #expect(stopped.excludingLogSegments.collections == assembled.excludingLogSegments.collections)
        #expect(await Self.inspect(scheduler, at: "Stop").excludingLogSegments == idle.excludingLogSegments)

        // Логи: записи приложения сохранены; окно логов открыто, дополнено и закрыто — здесь без показа на экране.
        let logStore: SegmentedLogStore = try #require(Self.stored("logStore", of: composition))
        let logFeed: LogFeed = try #require(Self.stored("logFeed", of: composition))
        #expect(logStore.state == .available)
        #expect(logStore.latestRecords(limit: 500).contains { $0.source == .manager })
        let logWindow = LogWindowController(store: logStore, feed: logFeed)
        logWindow.load(status: await supervisor.status)
        let opened = Self.inspect(object: logWindow, at: "log window opened")
        #expect(opened.present["model"] == true)
        #expect((opened.collections["model.records"] ?? 0) > 0)
        #expect(opened.flags["feed.isOpen"] == true)
        // Новая запись приходит окну через главную очередь.
        _ = await supervisor.start()
        #expect(await shows(.running))
        #expect(
            await stand.eventually {
                (logFeed.storedState.first { $0.name == "records" }?.value as? [StoredLogRecord])?.isEmpty == false
            })
        logWindow.deliverNewRecords()
        Self.inspect(object: logWindow, at: "log window updated")
        Self.inspect(object: delegate, at: "log window updated")
        _ = await supervisor.stop()
        #expect(await shows(.stopped))
        logWindow.unload()
        let closed = Self.inspect(object: logWindow, at: "log window closed")
        #expect(closed.present["model"] == false)
        #expect(closed.flags["feed.isOpen"] == false)
        #expect(closed.collections["feed.records"] == 0)

        // Окно настроек: создаётся по команде Settings…; здесь — без показа на экране.
        let window = SettingsWindowController(store: stand.settings) {}
        let settings = Self.inspect(object: window, at: "Settings window")
        #expect(settings.present["view"] == true)
        #expect(settings.present["view.binary"] == true && settings.present["view.configuration"] == true)
    }

    // MARK: - Снимки состояния за Mutex

    @Test func everySnapshotNamesExactlyTheFieldsOfItsType() throws {
        // Каждый тип со значениями за `Mutex` обходится сам: снимок называет ровно свои поля.
        let temporary = try TemporaryDirectory(prefix: "wpm-inventory")
        let lock = FileInstanceLock(directory: AppDirectory(url: temporary.url.appendingPathComponent("app", isDirectory: true)))
        var pipeEnds: [Int32] = [0, 0]
        try #require(pipe(&pipeEnds) == 0)
        defer { close(pipeEnds[1]) }
        // Читатель закрывает свой конец сам.
        let reader = OutputReader(descriptor: pipeEnds[0], consumer: FakeOutputConsumer())
        defer { reader.discard() }
        let monitor = ProcessExitMonitor(pid: getpid(), onExit: {})
        defer { monitor.cancel() }
        let objects: [Any] = [
            LaunchCancellation(), DeferredTermination { _ in }, SystemPreflightRunner(), monitor, reader, lock,
            ProbeAttempt(deadline: MonotonicInstant(nanoseconds: 0), now: { MonotonicInstant(nanoseconds: 0) }), CheckGate(clock: FakeClock()),
            SegmentedLogStore(logs: temporary.url.appendingPathComponent("Logs")),
            LogPipeline(store: FakeLogStore(), state: .available, clock: FakeClock()), LogFeed {}, QueuedLogStore(FakeLogStore()),
        ]

        #expect(Set(objects.map(Self.typeName)) == Set(Self.snapshots.keys))
        for object in objects {
            let report = Self.inspect(object: object, at: Self.typeName(object))
            // Каждое названное поле дошло до описи.
            let type = Self.typeName(object)
            for field in Self.snapshots[type] ?? [] {
                #expect(report.present[field] != nil, "'\(type).\(field)' was not visited")
            }
        }
        // Поля снимков — служебные значения с назначением и границей.
        for (type, fields) in Self.snapshots {
            for field in fields { #expect(Self.operationValues["\(type).\(field)"] != nil, "'\(type).\(field)' has no purpose") }
        }
    }
}
