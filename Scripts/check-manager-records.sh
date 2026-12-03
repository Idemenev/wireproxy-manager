#!/bin/bash
# Сверка записей приложения с каталогом сообщений и проверка аргументов
# процесса (quickstart.md, «Проверка обращения с секретами и логами на
# рабочей конфигурации»; R-26, FR-037).
#
#   Scripts/check-manager-records.sh [--app-dir <каталог приложения>]
#
# Каталог приложения по умолчанию — `$WPM_APP_DIRECTORY` либо
# `~/Library/Application Support/WireproxyManager`. Проверку выполняет
# `wpm-measure records` (Sources/wpm-measure/ManagerRecords.swift): строки
# сегментов разбираются как JSON при любом порядке полей и засчитываются,
# только если записаны в той форме, в какой их пишет хранилище; текст каждой
# записи приложения сверяется с каталогом сообщений вместе с допустимостью
# значений полей; аргументы процесса берутся у ядра, принадлежность процесса
# подтверждается до и после их чтения. Утилита только читает и не печатает содержимое записей и
# аргументы — только числа и итог.
#
# Код завершения: 0 и последняя строка `all manager records match the
# catalogue` — записи приложения есть и все совпали с каталогом, нечитаемых
# строк нет, аргументы — `-c /dev/stdin` либо работающего экземпляра нет;
# 1 (`result: failed`) — иначе, в том числе если аргументы не подтверждены;
# 2 — итог не засчитан: логов нет, они не читаются или записей приложения нет.

set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIRECTORY="${WPM_APP_DIRECTORY:-${HOME:-}/Library/Application Support/WireproxyManager}"
while [ $# -gt 0 ]; do
    case "$1" in
        --app-dir) APP_DIRECTORY="${2:-}"; shift 2 ;;
        *) echo "usage: $0 [--app-dir <directory>]" >&2; exit 2 ;;
    esac
done

MEASURE="${WPM_MEASURE:-}"
if [ -z "$MEASURE" ]; then
    (cd "$ROOT" && swift build -c release --product wpm-measure >/dev/null) || { echo "wpm-measure cannot be built" >&2; exit 2; }
    MEASURE="$(cd "$ROOT" && swift build -c release --show-bin-path)/wpm-measure"
fi
exec "$MEASURE" records --app-directory "$APP_DIRECTORY"
