#!/bin/bash
# Учёт сетевого обмена собранного приложения по интерфейсам (R-12, SC-011,
# SC-014; quickstart.md, «Проверка отсутствия прямых соединений и DNS-утечек»).
#
#   Scripts/watch-network.sh [--pid <PID>] <секунды>
#
# Пока идёт наблюдение, пользователь выполняет шаги из quickstart.md. Три
# наблюдателя `nettop` считают обмен процесса WireproxyManager: без отбора по
# интерфейсу, только loopback и только внешние интерфейсы. Прав
# администратора не нужно. Каждый пишет через псевдотерминал, и каждая
# строка получает монотонную отметку поступления (`wpm-measure stamp`):
# длительность интервала подтверждается и по ней, а не только по настенным
# часам `nettop`. Выборок на 70 больше заданного числа секунд:
# граница интервала — выборка, в которой у процесса уже есть строка, а строка
# появляется с первой проверкой Manager — не позже чем через минуту.
#
# Вердикт выносит `wpm-measure network-verdict` (P1.7):
#   0  PASS — за подтверждённый общий интервал не короче заданного приращения
#      счётчиков без отбора и loopback совпали и не равны нулю, внешнего
#      обмена нет: `all traffic of the application is on loopback`;
#   1  FAIL — обмен вне loopback;
#   2  NOT COUNTED — наблюдение недостоверно: сборщик завершился с ошибкой,
#      выборки неполны или повреждены, интервал не подтверждён, экземпляр
#      приложения сменился, обмена не было. Пустой вывод сборщика отсутствием
#      обмена не считается.
#
# Скрипт только наблюдает: приложение и wireproxy он не запускает и не
# останавливает, сигналов не отправляет.

set -euo pipefail

# Запас выборок; тестам скрипта — `WPM_NETWORK_MARGIN`.
MARGIN="${WPM_NETWORK_MARGIN:-70}"
case "$MARGIN" in ''|*[!0-9]*) echo "WPM_NETWORK_MARGIN must be a number" >&2; exit 64 ;; esac
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

measure_tool() {
    if [ -n "${WPM_MEASURE:-}" ]; then
        MEASURE="$WPM_MEASURE"
        return
    fi
    (cd "$ROOT" && swift build -c release --product wpm-measure >/dev/null)
    MEASURE="$(cd "$ROOT" && swift build -c release --show-bin-path)/wpm-measure"
}

not_counted() {
    echo "measurement NOT COUNTED: $1"
    echo "verdict=NOT_COUNTED"
    exit 2
}

# Внутренний вход для тестов скрипта: вердикт по сохранённому наблюдению.
if [ "${1:-}" = "--evaluate" ]; then
    measure_tool
    exec "$MEASURE" network-verdict --directory "${2:?directory}" --pid "${3:?pid}" --seconds "${4:?seconds}" --samples "${5:?samples}"
fi

PID=""
if [ "${1:-}" = "--pid" ]; then
    PID="${2:?pid}"
    shift 2
fi
SECONDS_TO_WATCH="${1:-}"
case "$SECONDS_TO_WATCH" in
    ''|*[!0-9]*|0) echo "usage: Scripts/watch-network.sh [--pid <PID>] <seconds>" >&2; exit 64 ;;
esac
if [ -z "$PID" ]; then
    PIDS="$(pgrep -x WireproxyManager || true)"
    [ "$(printf '%s\n' "$PIDS" | grep -c .)" -eq 1 ] || not_counted "exactly one running WireproxyManager is required"
    PID="$PIDS"
fi
NETTOP="${WPM_NETTOP:-/usr/bin/nettop}"
SAMPLES=$((SECONDS_TO_WATCH + MARGIN))

measure_tool
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wpm-network.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

"$MEASURE" identity --pid "$PID" > "$WORK/identity-before.txt" || not_counted "process $PID cannot be identified"

# Один сборщик: вывод, код завершения и монотонные моменты запуска и конца.
collect() {
    local name="$1" started ended code=0
    shift
    started="$("$MEASURE" clock | cut -d' ' -f1)"
    # Псевдотерминал: выборки выводятся по мере получения, и каждая строка
    # получает монотонную отметку поступления. Код — `nettop`, переданный `script`.
    script -q /dev/null "$NETTOP" -P -p "$PID" "$@" -L "$SAMPLES" -s 1 -x -n < /dev/null 2> "$WORK/$name.err" \
        | "$MEASURE" stamp > "$WORK/$name.csv" || code=$?
    ended="$("$MEASURE" clock | cut -d' ' -f1)"
    echo "$code $started $ended" > "$WORK/$name.status"
}

echo "Watching the network traffic of WireproxyManager (PID $PID) for $SECONDS_TO_WATCH s and $MARGIN s more"
collect all &
ALL=$!
collect loopback -t loopback &
LOOPBACK=$!
collect external -t external &
EXTERNAL=$!
# Каждый сборщик ждётся отдельно; его код — в файле состояния.
wait "$ALL" || true
wait "$LOOPBACK" || true
wait "$EXTERNAL" || true
"$MEASURE" identity --pid "$PID" > "$WORK/identity-after.txt" || true

CODE=0
"$MEASURE" network-verdict --directory "$WORK" --pid "$PID" --seconds "$SECONDS_TO_WATCH" --samples "$SAMPLES" || CODE=$?
exit "$CODE"
