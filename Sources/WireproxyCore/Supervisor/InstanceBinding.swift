extension InstanceRecordStore {
    /// Удаляет запись, только если она принадлежит экземпляру с этим маркером
    /// запуска. Запись другого экземпляра и запись, которую не удалось
    /// прочитать, остаются на месте. Возвращает, удалена ли запись.
    @discardableResult
    public func remove(ifLaunchMarkerIs marker: String) throws(InstanceRecordStoreFailure) -> Bool {
        guard case .record(let record) = read(), record.launchMarker == marker else { return false }
        try remove()
        return true
    }
}

/// Экземпляр процесса, с которым сейчас работает приложение (R-08).
///
/// Экземпляр определяется маркером запуска. События завершения приходят с
/// маркером своего экземпляра: событие другого экземпляра — запоздавшее, оно
/// не меняет ни привязку, ни токен, ни запись. Объект не потокобезопасен: им
/// пользуется один исполнитель.
public final class InstanceBinding {
    private let store: any InstanceRecordStore
    /// Маркер привязанного экземпляра; `nil`, если экземпляра нет.
    public private(set) var marker: String?
    /// Токен после подтверждения принадлежности: сигналы — только по нему.
    public private(set) var token: ProcessToken?

    public init(store: any InstanceRecordStore) {
        self.store = store
    }

    /// Привязывает экземпляр: перед запуском процесса либо при взятии под
    /// управление. Пока привязан другой экземпляр, новый не принимается.
    public func begin(marker: String) -> Bool {
        guard self.marker == nil else { return false }
        self.marker = marker
        return true
    }

    /// Принадлежность привязанного экземпляра подтверждена.
    public func confirm(marker: String, token: ProcessToken) -> Bool {
        guard self.marker == marker else { return false }
        self.token = token
        return true
    }

    /// Экземпляр завершился. `false` — событие относится не к привязанному
    /// экземпляру и ничего не меняет. Запись удаляется, только если она
    /// принадлежит этому экземпляру; если удалить её не удалось, она остаётся
    /// и новый запуск по ней отклоняется.
    public func end(marker: String) -> Bool {
        guard self.marker == marker else { return false }
        self.marker = nil
        token = nil
        _ = try? store.remove(ifLaunchMarkerIs: marker)
        return true
    }
}
