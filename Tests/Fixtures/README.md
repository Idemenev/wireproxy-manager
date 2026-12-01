# Тестовые конфигурации

Конфигурации для автоматических тестов и негативных сценариев (TR-005,
SC-022). **Все ключи, имена и пароли в этом каталоге искусственные**: настоящих
секретов и рабочих конфигураций здесь нет и быть не должно.

- Ключи `PrivateKey` и `PublicKey` — запись в base64 читаемого текста длиной
  32 байта, например `wireproxy-manager-test-key-00001`. Настоящими ключами
  WireGuard они не являются.
- Имена и пароли прокси начинаются с `wpm-test-`.
- `Endpoint` указывает на loopback: туннель по этим файлам не поднимается.
- Адреса прокси — `127.0.0.1:18088` и `127.0.0.1:11080`, чтобы не совпадать с
  рабочими адресами пользователя. Остальные локальные сервисы в
  `valid-all-services.ini` — на портах 10443, 12222 и 15353.

## Расширение файлов

Файлы имеют расширение `.ini`, а не `.conf`: `.gitignore` репозитория
исключает `*.conf`, чтобы рабочая конфигурация не попала в репозиторий.

## Права доступа

Git не хранит режим 0600, а приложение отклоняет файл, доступный группе или
остальным. Тест копирует нужный файл во временный каталог и задаёт режим сам.

## Допустимые конфигурации

| Файл | Что проверяет |
|------|---------------|
| `valid-single-proxy.ini` | Один прокси `[http]` |
| `valid-http-socks5.ini` | `[http]` и `[Socks5]` с разными именем и паролем, заданными значением |
| `valid-linked.ini`, `valid-linked-wg.ini` | Связанный файл по ключу `WGConfig` |
| `valid-env-references.ini` | Ссылки на окружение в `PrivateKey`, `Username`, `Password` |
| `valid-all-services.ini` | Все виды локальных сервисов; один адрес — `[::1]` |

Для `valid-env-references.ini` тест задаёт искусственные значения переменных
`WPM_FIXTURE_PRIVATE_KEY`, `WPM_FIXTURE_HTTP_USER` и
`WPM_FIXTURE_HTTP_PASSWORD`.

## Конфигурации с отказом

В каждом файле одно отклонение от подмножества из
[contracts/config-subset.md](../../specs/001-wireproxy-manager-mvp/contracts/config-subset.md).
Ожидаемый вид отказа записан во второй строке файла.

| Файл | Вид отказа |
|------|------------|
| `refused-quoted-value.ini` | значение в кавычках |
| `refused-comment-in-value.ini` | комментарий в значении |
| `refused-line-continuation.ini` | продолжение строки |
| `refused-malformed-line.ini` | неверная строка |
| `refused-empty-value.ini` | пустое значение |
| `refused-malformed-section-header.ini` | неверный заголовок секции |
| `refused-duplicate-key.ini` | повтор ключа |
| `refused-invalid-character.ini` | недопустимый символ |
| `refused-key-outside-section.ini` | ключ вне секции |
| `refused-interpolation.ini` | подстановка в значении |
| `refused-unsupported-section.ini` | неподдерживаемая секция |
| `refused-unsupported-key.ini` | неподдерживаемый ключ |
| `refused-required-key-missing.ini` | обязательный ключ отсутствует |
| `refused-no-interface.ini`, `refused-two-interfaces.ini` | нет `[Interface]` или их несколько |
| `refused-no-peer.ini` | нет `[Peer]` |
| `refused-no-proxy.ini` | нет ни одного прокси |
| `refused-linked-file-invalid.ini` | неверный связанный файл |
| `refused-bind-address-missing.ini` | `BindAddress` отсутствует |
| `refused-bind-address-not-loopback.ini` | адрес не из разрешённых |
| `refused-bind-address-malformed.ini` | неверная форма адреса или порта |
| `refused-env-reference-not-allowed.ini` | ссылка на окружение не разрешена |
| `refused-reserved-variable-name.ini` | зарезервированное имя переменной |
| `refused-variable-not-set.ini` | переменная не задана или пуста |

Переменную `WPM_FIXTURE_UNSET_VARIABLE` задавать нельзя: на её отсутствии
построен `refused-variable-not-set.ini`.

Отказы группы «Файл» (владелец, права доступа, ACL, размер, изменение во время
чтения) и отказы предварительной проверки готовых файлов не имеют: такие
условия тест создаёт сам во временном каталоге.
