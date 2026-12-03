import AppKit
import Synchronization
import WireproxyCore
import WireproxySystem

/// Новые записи хранилища для открытого окна логов. Хранилище сообщает о
/// каждой сохранённой записи из потока записи; пока окно закрыто, запись
/// отбрасывается сразу. Пока открыто — копится не больше 500 записей до
/// ближайшего обновления окна, и обновление ставится в главную очередь одно на
/// пачку: поток вывода процесса окно не ждёт.
package final class LogFeed: Sendable {
    struct Pending {
        var isOpen = false
        /// Конец хранилища на момент снимка окна; до снимка — неизвестен.
        var through: LogPosition?
        /// Сегменты удалены после снимка: окно перечитывает снимок.
        var isStale = false
        var records: [(record: StoredLogRecord, position: LogPosition)] = []
        var isScheduled = false
    }

    private let pending = Mutex(Pending())
    private let deliver: @Sendable () -> Void

    /// `deliver` вызывается в главной очереди, когда есть что показать.
    package init(deliver: @escaping @Sendable () -> Void) {
        self.deliver = deliver
    }

    /// Событие хранилища: сохранённая запись либо удаление сегментов. После
    /// удаления окно берёт снимок заново, какие бы сегменты ни удалились.
    package func received(_ event: LogStoreEvent) {
        let schedule = pending.withLock { pending -> Bool in
            guard pending.isOpen else { return false }
            switch event {
            case .segmentsRemoved:
                pending.isStale = true
                pending.records = []
            case .appended(let record, let position):
                guard !pending.isStale, pending.through.map({ position > $0 }) ?? true else { return false }
                pending.records.append((record, position))
                if pending.records.count > LogWindowModel.limit { pending.records.removeFirst(pending.records.count - LogWindowModel.limit) }
            }
            defer { pending.isScheduled = true }
            return !pending.isScheduled
        }
        if schedule { DispatchQueue.main.async(execute: deliver) }
    }

    /// Окно открывается: записи копятся с этого момента, ещё до снимка.
    func open() {
        pending.withLock { $0 = Pending(isOpen: true) }
    }

    /// Снимок взят: записи, вошедшие в него, не показываются второй раз.
    func snapshotTaken(through: LogPosition) {
        pending.withLock { pending in
            pending.through = through
            pending.records.removeAll { $0.position <= through }
        }
    }

    func close() {
        pending.withLock { $0 = Pending() }
    }

    /// Накопленные записи по порядку; `nil` — снимок окна устарел и берётся
    /// заново. Следующая запись снова поставит обновление.
    func take() -> [StoredLogRecord]? {
        pending.withLock { pending in
            defer {
                pending.records = []
                pending.isScheduled = false
            }
            return pending.isStale ? nil : pending.records.map(\.record)
        }
    }
}

extension LogFeed: StoredStateReporting {
    /// Открыто ли окно, граница снимка, записи до обновления окна, поставлено ли обновление (R-19).
    package var storedState: [(name: String, value: Any)] {
        pending.withLock {
            [
                ("isOpen", $0.isOpen), ("through", $0.through as Any), ("isStale", $0.isStale),
                ("records", $0.records.map(\.record)), ("isScheduled", $0.isScheduled),
            ]
        }
    }
}

/// Окно логов (contracts/ui.md, «Окно логов»; FR-034, FR-054, FR-070, FR-036).
/// Модель окна существует, только пока окно открыто. Значка в Dock при
/// открытом окне нет: политика активации приложения не меняется (FR-002).
@MainActor
package final class LogWindowController: NSWindowController, NSWindowDelegate {
    private let store: SegmentedLogStore
    private let feed: LogFeed
    private var model: LogWindowModel?
    private var view: LogWindowView?

    package init(store: SegmentedLogStore, feed: LogFeed) {
        self.store = store
        self.feed = feed
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 460), styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: true)
        window.title = "Wireproxy Manager Logs"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 240)
        super.init(window: window)
        let view = LogWindowView()
        window.contentView = view
        window.delegate = self
        self.view = view
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Открывает окно: последние записи хранилища и строка состояния по текущему процессу.
    func show(status: SupervisorStatus) {
        if model == nil {
            load(status: status)
            window?.center()
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Модель окна: снимок хранилища, после которого окно дополняется новыми записями.
    /// Отдельно от показа — так её проверяет обход состояния без окна на экране.
    package func load(status: SupervisorStatus) {
        model = LogWindowModel(storage: store.state, records: takeSnapshot(), status: status)
        render()
    }

    /// Снимок хранилища; лента копит новые записи с момента перед снимком.
    private func takeSnapshot() -> [StoredLogRecord] {
        feed.open()
        let snapshot = store.snapshot(limit: LogWindowModel.limit)
        feed.snapshotTaken(through: snapshot.through)
        return snapshot.records
    }

    /// Новые записи, накопленные с прошлого обновления. Если сегменты удалены,
    /// записи берутся заново: предел хранения важнее числа строк.
    package func deliverNewRecords() {
        guard model != nil else { return }
        guard let records = feed.take() else {
            model?.replaceRecords(takeSnapshot())
            render()
            return
        }
        guard !records.isEmpty else { return }
        for record in records { model?.append(record) }
        render()
    }

    /// Состояние процесса изменилось: строка FR-070 появляется и исчезает вместе с ним.
    func update(_ status: SupervisorStatus) {
        guard var current = model else { return }
        current.update(status)
        guard current != model else { return }
        model = current
        render()
    }

    package func windowWillClose(_ notification: Notification) {
        unload()
    }

    /// Окно закрыто: буфер окна удаляется (data-model.md, «Буфер окна логов»).
    package func unload() {
        feed.close()
        model = nil
        view?.clear()
    }

    private func render() {
        guard let model else { return }
        view?.show(model)
    }
}
