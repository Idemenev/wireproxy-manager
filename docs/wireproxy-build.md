# Сборка awg-wireproxy

Wireproxy Manager управляет внешним исполняемым файлом awg-wireproxy и сам его
не собирает и не распространяет. Конституция проекта требует документировать
происхождение, версию и способ сборки этого файла. Этот документ описывает
бинарник, с которым приложение работает сейчас.

Сведения проверены 2026-11-29 командами из раздела
[«Как проверить сведения»](#как-проверить-сведения). Бинарник при подготовке
документа не пересобирался.

## Сводка

| Параметр | Значение |
|----------|----------|
| Исходный репозиторий | `https://github.com/bropines/awg-wireproxy.git` |
| Git tag | `v2.1.0` |
| Git commit | `02588433b6328171b594d76f3f16bd3404258a83` |
| Время коммита | 2026-10-09T15:08:36Z |
| Версия Go при сборке | `go1.27.1` |
| Платформа | `darwin/arm64` |
| Расположение бинарника | `~/awg-wireproxy/build/wireproxy` |
| Размер | 15 876 338 байт |
| SHA-256 | `abdf5f5ed787793195cf98249098577c7e28632bed01305f0a196c97023606e9` |

Бинарник лежит вне репозитория Wireproxy Manager и в него не копируется. Файл
называется `wireproxy`, хотя проект называется awg-wireproxy.

## Происхождение исходников

- Локальный каталог исходников: `~/awg-wireproxy`.
- `origin` указывает на `https://github.com/bropines/awg-wireproxy.git`.
- `HEAD` — коммит `02588433b6328171b594d76f3f16bd3404258a83`, ветка `master`.
- На этот коммит указывает аннотированный тег `v2.1.0`;
  `git describe --tags --always --dirty` выводит `v2.1.0` без суффикса `-dirty`.
- `git status --short` ничего не выводит: изменённых и неотслеживаемых файлов в
  рабочем каталоге нет.

В бинарник записаны `vcs.revision=02588433b6328171b594d76f3f16bd3404258a83` и
`vcs.modified=false`. Это означает, что он собран из этого коммита и на момент
сборки в рабочем каталоге не было несохранённых изменений.

## Версия

Сборку следует идентифицировать по Git commit и тегу `v2.1.0`.

Версия главного модуля в метаданных бинарника другая:
`v1.2.6-0.20261009150836-02588433b632`. Это псевдоверсия, которую Go вычисляет
сам. Вероятная причина: путь модуля `github.com/bropines/awg-wireproxy` не
содержит суффикса `/v2`, поэтому тег `v2.1.0` не считается версией модуля, и
за основу берётся последний тег первой мажорной версии — `v1.2.5`. Причина не
проверялась; расхождение не означает, что бинарник собран из другого кода:
короткий хеш в псевдоверсии совпадает с коммитом.

## Версия Go

- Бинарник собран `go1.27.1` — это записано в самом файле.
- В `go.mod` указано `go 1.27.1`, строки `toolchain` нет.
- На момент проверки установлен `go1.27.4 darwin/arm64`, то есть не та версия,
  которой собран бинарник. Это важно для повторной сборки.

## Параметры сборки

### Подтверждено метаданными бинарника

Источник — вывод `go version -m build/wireproxy`.

| Параметр | Значение |
|----------|----------|
| Собираемый пакет | `github.com/bropines/awg-wireproxy/cmd/wireproxy` |
| Версия Go | `go1.27.1` |
| `-buildmode` | `exe` |
| `-compiler` | `gc` |
| `-trimpath` | `true` |
| `CGO_ENABLED` | `0` |
| `GOOS` | `darwin` |
| `GOARCH` | `arm64` |
| `GOARM64` | `v8.0` |
| `vcs` | `git` |
| `vcs.revision` | `02588433b6328171b594d76f3f16bd3404258a83` |
| `vcs.time` | `2026-10-09T15:08:36Z` |
| `vcs.modified` | `false` |

Записи `-tags` в метаданных нет.

### Команда первоначальной сборки

По сведениям владельца, бинарник собран командой:

```bash
GOTOOLCHAIN=local CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -mod=readonly -trimpath -o build/wireproxy ./cmd/wireproxy
```

Команда согласуется с метаданными, но целиком по бинарнику не подтверждается.

| Часть команды | Статус |
|---------------|--------|
| `CGO_ENABLED=0`, `GOOS=darwin`, `GOARCH=arm64`, `-trimpath` | Подтверждено метаданными |
| `./cmd/wireproxy` | Подтверждено: путь пакета записан в бинарнике |
| `GOTOOLCHAIN=local` | Не записывается в бинарник. Согласуется с версией `go1.27.1`, только если тогда была установлена именно она |
| `-mod=readonly` | Не записывается в бинарник |
| `-o build/wireproxy` | Не записывается в бинарник. Согласуется с расположением файла |
| Отсутствие `-ldflags` | Не подтверждается: при `-trimpath` Go не записывает `-ldflags` в метаданные, поэтому их отсутствие там ничего не доказывает |

Косвенный признак по `-ldflags`: в бинарнике есть таблица символов и
отладочные сегменты DWARF, то есть флаги `-s` и `-w` не применялись.

## Версии зависимостей

Версии и хеши записаны в бинарнике. Каждая строка сверена с `go.mod` и `go.sum`
коммита `02588433b6328171b594d76f3f16bd3404258a83`: все 14 модулей совпадают.
Директив `replace` в `go.mod` нет.

| Модуль | Версия |
|--------|--------|
| `github.com/MakeNowJust/heredoc/v2` | `v2.0.1` |
| `github.com/akamensky/argparse` | `v1.4.0` |
| `github.com/amnezia-vpn/amneziawg-go/v3` | `v3.1.20260828` |
| `github.com/go-ini/ini` | `v1.67.0` |
| `github.com/google/btree` | `v1.1.3` |
| `github.com/landlock-lsm/go-landlock` | `v0.10.1` |
| `github.com/things-go/go-socks5` | `v0.1.3` |
| `golang.org/x/crypto` | `v0.57.0` |
| `golang.org/x/exp` | `v0.0.0-20250711185948-6ae5c78190dc` |
| `golang.org/x/net` | `v0.59.0` |
| `golang.org/x/sys` | `v0.48.0` |
| `golang.org/x/time` | `v0.15.0` |
| `gvisor.dev/gvisor` | `v0.0.0-20261009044828-bd481cb16efb` |
| `suah.dev/protect` | `v1.2.4` |

Хеши модулей из метаданных бинарника:

```text
github.com/MakeNowJust/heredoc/v2       v2.0.1                              h1:rlCHh70XXXv7toz95ajQWOWQnN4WNLt0TdpZYIR/J6A=
github.com/akamensky/argparse           v1.4.0                              h1:YGzvsTqCvbEZhL8zZu2AiA5nq805NZh75JNj4ajn1xc=
github.com/amnezia-vpn/amneziawg-go/v3  v3.1.20260828                       h1:D8d8gGvwXcTxUIsE4z6F6vjy4/VZddu95vMNtOygh1c=
github.com/go-ini/ini                   v1.67.0                             h1:z6ZrTEZqSWOTyH2FlglNbNgARyHG8oLW9gMELqKr06A=
github.com/google/btree                 v1.1.3                              h1:CVpQJjYgC4VbzxeGVHfvZrv1ctoYCAI8vbl07Fcxlyg=
github.com/landlock-lsm/go-landlock     v0.10.1                             h1:MkvuYeTgGRpOnROAO9V2gV3C5lctFr6O0b9wnPWcQWk=
github.com/things-go/go-socks5          v0.1.3                              h1:W6lC9bUiuubcVVGU5BRRrwUP6k/7HEwrJm5O+mIUHDE=
golang.org/x/crypto                     v0.57.0                             h1:3ZVCjf8Ggz7zneR/EHRVx68Ctf+2pmIMP2UFhh9cC6M=
golang.org/x/exp                        v0.0.0-20250711185948-6ae5c78190dc  h1:TS73t7x3KarrNd5qAipmspBDS1rkMcgVG/fS1aRb4Rc=
golang.org/x/net                        v0.59.0                             h1:5zfYln+w5XCxwrnMMJPufRgNoXEaGxl0wo5GqPXyues=
golang.org/x/sys                        v0.48.0                             h1:bbX/i/6MgT9BVLM9RT1thmxL04yeTAhbEz4SyadbXoo=
golang.org/x/time                       v0.15.0                             h1:bbrp8t3bGUeFOx08pvsMYRTCVSMk89u4tKbNOZbp88U=
gvisor.dev/gvisor                       v0.0.0-20261009044828-bd481cb16efb  h1:FCtYhoVt78v8F7zzA68Aj0ZeyJuRd5goKlIV+99UsUw=
suah.dev/protect                        v1.2.4                              h1:iVZG/zQB63FKNpITDYM/cXoAeCTIjCiXHuFVByJFDzg=
```

## Архитектура и размер бинарника

| Параметр | Значение | Источник |
|----------|----------|----------|
| Формат | Mach-O 64-bit executable arm64 | `file` |
| Архитектуры | только `arm64` | `lipo -archs` |
| Размер | 15 876 338 байт | `stat` |
| Минимальная версия macOS | 13.0 | `otool -l`, запись `LC_BUILD_VERSION` |
| Подпись кода | ad-hoc, поставлена компоновщиком; `TeamIdentifier` не задан | `codesign -dv` |
| Время изменения файла | 2026-11-28 22:11:48 +0400 | `stat` |

Подпись ad-hoc означает, что файл не подписан сертификатом разработчика и не
нотаризован. Время изменения файла не доказывает время сборки: оно меняется и
при копировании.

## Контрольная сумма

```text
abdf5f5ed787793195cf98249098577c7e28632bed01305f0a196c97023606e9  build/wireproxy
```

SHA-256 вычислен 2026-11-29 командой `shasum -a 256` и совпадает со значением,
которое сообщил владелец.

## Как проверить сведения

Команды выполняются в каталоге `~/awg-wireproxy` и ничего не изменяют.

```bash
git remote get-url origin
git rev-parse HEAD
git describe --tags --always --dirty
git status --short
go version -m build/wireproxy
file build/wireproxy
shasum -a 256 build/wireproxy
```

Ожидаемые результаты приведены в разделах выше. Если контрольная сумма или
коммит отличаются, бинарник заменён, и документ нужно обновить.

## Повторная сборка

Побайтовая воспроизводимость не проверялась: при подготовке документа бинарник
не пересобирался. Инструкция ниже описывает, как собрать файл с теми же
параметрами и сравнить результат, но совпадение контрольной суммы не
гарантируется.

1. Получить исходники нужной версии и убедиться, что это тот же коммит:

   ```bash
   git clone https://github.com/bropines/awg-wireproxy.git
   cd awg-wireproxy
   git checkout v2.1.0
   git rev-parse HEAD
   ```

   Последняя команда должна вывести
   `02588433b6328171b594d76f3f16bd3404258a83`.

2. Обеспечить Go версии 1.27.1. С установленным `go1.27.4` значение
   `GOTOOLCHAIN=local` из первоначальной команды даст сборку другой версией Go.
   Чтобы использовать 1.27.1, нужно либо установить именно её, либо указать
   `GOTOOLCHAIN=go1.27.1` — тогда Go загрузит этот набор инструментов из сети.

3. Собрать в отдельный файл, чтобы не перезаписать рабочий бинарник:

   ```bash
   GOTOOLCHAIN=go1.27.1 CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -mod=readonly -trimpath -o build/wireproxy.rebuild ./cmd/wireproxy
   ```

4. Сравнить результат с рабочим бинарником:

   ```bash
   go version -m build/wireproxy.rebuild
   shasum -a 256 build/wireproxy build/wireproxy.rebuild
   ```

Сначала сравниваются метаданные: версия Go, параметры сборки, `vcs.revision` и
версии зависимостей должны совпасть с этим документом. Если метаданные
совпадают, а контрольные суммы нет, это не доказывает подмену: на результат
могут влиять параметры, которые в бинарник не записываются, в первую очередь
`-ldflags`.

## Что не проверялось

- Побайтовая воспроизводимость сборки.
- Точная команда первоначальной сборки: подтверждены только параметры,
  записанные в бинарник.
- Причина расхождения между тегом `v2.1.0` и псевдоверсией модуля.
- Соответствие локального тега `v2.1.0` тегу в удалённом репозитории: сетевых
  обращений к нему не выполнялось.
- Содержимое VPN-конфигураций и приватные ключи при подготовке документа не
  читались.

## Когда обновлять документ

Документ описывает один конкретный файл. При замене бинарника — новая версия
awg-wireproxy, другая версия Go, другие параметры сборки — нужно заново
выполнить команды проверки и обновить коммит, версию Go, зависимости, размер и
контрольную сумму.
