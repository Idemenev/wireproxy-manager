import WireproxyCore

/// Проба соединения для приложения: системная проверка сертификата, срок
/// 5 секунд (R-12). Остальной код приложения сетевых API не называет.
public enum SystemConnectivityProbe {
    public static func make() -> any ConnectivityProbe {
        TunnelProbe()
    }
}
