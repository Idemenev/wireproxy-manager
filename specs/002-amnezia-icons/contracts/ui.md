# Контракт интерфейса: значок в строке меню (изменения 002)

Дополняет [контракт MVP](../../001-wireproxy-manager-mvp/contracts/ui.md),
таблицу значков. Остальное в контракте MVP не меняется.

| Состояние | Значок | Приглушён | Описание для VoiceOver |
|-----------|--------|-----------|------------------------|
| `stopped` | логотип (`MenuBarIcon`, шаблонный) | да | Wireproxy stopped |
| `checking` | `circle.dotted` | нет | Wireproxy running, checking connection |
| `available` | логотип (`MenuBarIcon`, шаблонный) | нет | Wireproxy running, connection available |
| `unavailable` | `exclamationmark.triangle.fill` | нет | Wireproxy running, connection unavailable |
| `checkUnavailable` | `questionmark.circle` | нет | Wireproxy running, connection check unavailable |
| `failed` | `xmark.octagon.fill` | нет | Wireproxy failed |

- Пара «значок, приглушён» у всех шести состояний разная (FR-007).
- Иконка приложения — `AppIcon.icns` в ресурсах пакета, ключ
  `CFBundleIconFile` = `AppIcon` в `Info.plist`.
