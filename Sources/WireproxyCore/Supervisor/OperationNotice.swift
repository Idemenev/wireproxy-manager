/// Ошибка операции (data-model.md `OperationNotice`): показывается отдельно от
/// состояния процесса и новых состояний не вводит.
public enum OperationNotice: Error, Sendable, Hashable {
    /// Процесс не завершился за 6 секунд (FR-057).
    case stopFailed
    /// Запуск невозможен из-за занятых адресов (FR-016, FR-058).
    case proxyAddressUnavailable([SocketEndpoint])
    /// Отказ проверки конфигурации с причиной: сообщение разбора, чтения
    /// файлов либо предварительной проверки.
    case configurationRefused(DiagnosticMessage)
    /// Итог проверки принадлежности — «сведения недоступны» или «неоднозначно»; Start отклонён (R-08).
    case previousProcessUnverifiable
    /// Процесс взят под управление, но переменной с учётными данными у него нет (R-08).
    case proxyCredentialsNotRecovered(ProxyReference)

    /// Собственное сообщение приложения для этой ошибки (R-26).
    public var message: DiagnosticMessage {
        switch self {
        case .stopFailed: .stopFailed
        case .proxyAddressUnavailable(let endpoints): .proxyAddressUnavailable(endpoints)
        case .configurationRefused(let message): message
        case .previousProcessUnverifiable: .previousProcessUnverifiable
        case .proxyCredentialsNotRecovered(let proxy): .proxyCredentialsNotRecovered(proxy)
        }
    }
}
