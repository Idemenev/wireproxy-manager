#!/bin/bash
# Срок показа результата ручной проверки на настоящих часах (SC-004, FR-068,
# R-12; quickstart.md, «Предел автоматического обнаружения потери соединения»).
#
#   caffeinate -i Scripts/check-manual-result.sh
#
# Запускается при состоянии `Running` не раньше чем через минуту после Start
# или Restart, когда оба прокси показаны `Available`. Около полуминуты нельзя
# трогать мышь, клавиатуру, меню и настройки приложения: меню открывается
# само, Check Now скрипт нажимает сам через средства доступности.
#   1. Подготовка — нажатие Check Now (P). Оно начинает проверку либо
#      присоединяется к идущей (FR-068); через 6 секунд проверки в полёте нет
#      (срок — 5 секунд, FR-026), а плановая — не раньше чем через 55 секунд
#      (FR-025). Поэтому измеряемое нажатие начинает новую проверку. Это
#      логика планировщика, проверенная автоматическими тестами.
#   2. Через 6,5 секунды после P скрипт приостанавливает wireproxy
#      (`wpm-measure suspend`), нажимает Check Now и, держа меню открытым,
#      следит за значком и строками прокси; отсчёт — от нажатия, в монотонных
#      наносекундах. Меню, не открывшееся сразу после нажатия, открывается
#      снова в следующих наблюдениях — в пределах общего бюджета.
#   3. Возобновляет wireproxy и подтверждает возобновление.
#
# Итог и код завершения:
#   0  PASS — весь результат (значок «соединение недоступно» и каждый прокси
#      записи экземпляра `Unavailable` с причиной `Connection timed out`)
#      наблюдался не позже чем через 6 секунд после нажатия;
#   1  FAIL — наблюдение, начатое позже 6 секунд, результата ещё не видело;
#   2  NOT COUNTED — замер недостоверен: наблюдение пересекло предел,
#      результат не полон, фактические интервалы подготовки вышли за
#      запланированные, приостановка либо возобновление не подтверждены,
#      инструмент не сработал. Это не провал приёмки: замер повторяют.
#      Каталог замера сохраняется в домашнем каталоге, путь печатается.
#
# Приостанавливается только экземпляр из записи экземпляра Manager, по audit
# token. Возобновление гарантирует сторож: при обычном завершении, ошибке,
# сигналах и SIGKILL скрипта; не позже 25 секунд после приостановки. Замер
# требует, чтобы никто другой не управлял приостановкой wireproxy. Если
# убиты и скрипт, и посредник, и сторож, процесс возобновляет
# `wpm-measure suspend --app-directory <каталог замера> --recover`; готовую
# команду печатает предупреждение `WARNING`.

set -euo pipefail

LIMIT_MS=6000
BUDGET_MS=15000
MAX_SUSPEND=25
PREPARATION_NS=6000000000
SETTLE_NS=6500000000
KIND=manual

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=measure-common.sh
. "$ROOT/Scripts/measure-common.sh"

# Вердикт по сохранённым файлам замера: prepare.txt, suspension.txt,
# observe.txt, identity-before.txt, identity-after.txt.
evaluate() {
    local directory="$1" verdict elapsed prepared suspended pressed
    grep -q '^suspended_at_ns=' "$directory/suspension.txt" 2>/dev/null || not_counted "the suspension of wireproxy was not confirmed"
    if ! grep -qx 'resumed=confirmed' "$directory/suspension.txt" 2>/dev/null; then
        echo "WARNING: the resumption of wireproxy was not confirmed; run: $(recovery_command)"
        not_counted "the resumption of wireproxy was not confirmed"
    fi
    grep -qx 'resumed_by=command' "$directory/suspension.txt" || not_counted "wireproxy was resumed during the measurement"
    grep -qx "pressed=$ITEM" "$directory/observe.txt" 2>/dev/null || not_counted "the press of $ITEM is not confirmed"
    # Запланированные интервалы — по фактическим монотонным отметкам: задержки
    # самого инструмента не должны менять условия замера.
    prepared="$(value_of prepared_press_ns "$directory/prepare.txt")"
    suspended="$(value_of suspended_at_ns "$directory/suspension.txt")"
    pressed="$(value_of press_started_ns "$directory/observe.txt")"
    within_plan "$prepared" "$pressed" || not_counted "the measured press was not 6 to 55 s after the preparatory one"
    [ "$suspended" -ge $((prepared + PREPARATION_NS)) ] || not_counted "wireproxy was suspended before the preparatory check had to end"
    [ "$suspended" -lt "$pressed" ] || not_counted "wireproxy was not suspended before the measured press"
    cmp -s "$directory/identity-before.txt" "$directory/identity-after.txt" || not_counted "Manager is not the same instance"
    verdict="$(sed -n 's/^verdict=//p' "$directory/observe.txt" | tail -1)"
    case "$verdict" in
        FAIL)
            echo "the result of $ITEM was not shown within $LIMIT_MS ms: FAIL"
            return 1
            ;;
        PASS) ;;
        *) not_counted "$(sed -n 's/^reason=//p' "$directory/observe.txt" | tail -1)" ;;
    esac
    elapsed="$(value_of elapsed_ns "$directory/observe.txt")"
    echo "result of $ITEM shown within ${elapsed} ns; limit $LIMIT_MS ms: PASS"
    return 0
}

# Внутренний вход для тестов скрипта: вердикт по сохранённым файлам.
if [ "${1:-}" = "--evaluate" ]; then
    measure_tool
    CODE=0
    evaluate "${2:?directory}" || CODE=$?
    exit "$CODE"
fi

WORK=""
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

APP="$(one_pid -x WireproxyManager)" || not_counted "exactly one running WireproxyManager is required"
measure_tool
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wpm-manual.XXXXXX")"
"$MEASURE" identity --pid "$APP" > "$WORK/identity-before.txt" || not_counted "Manager cannot be identified"

# Шаг 1. Подготовка.
press_check_now press-1.txt
PREPARED="$PRESSED_AT"
echo "prepared_press_ns=$PREPARED" >> "$WORK/prepare.txt"

# Шаг 2. Посредник готов заранее; через 6,5 секунды — приостановка и измеряемое нажатие.
start_suspender "$MAX_SUSPEND"
expect_line "ready" 10 > /dev/null || not_counted "the suspension could not start: $(tail -2 "$WORK/suspension.txt" 2>/dev/null | tr '\n' ' ')"
wait_until "$((PREPARED + SETTLE_NS))"
echo stop >&7
expect_line "suspended_at_ns=" 5 > /dev/null || not_counted "the suspension of wireproxy was not confirmed"
echo "wireproxy is suspended"
CODE=0
"$MEASURE" observe --pid "$APP" --app-directory "$APP_DIRECTORY" --press "$ITEM" --expect "$AVAILABLE" --menu --wait "$UNAVAILABLE" \
    --limit-ms "$LIMIT_MS" --budget-ms "$BUDGET_MS" > "$WORK/observe.txt" 7>&- 8<&- || CODE=$?

# Шаг 3. Возобновление и итог.
finish_suspender
"$MEASURE" identity --pid "$APP" > "$WORK/identity-after.txt" || true
cat "$WORK/prepare.txt" "$WORK/suspension.txt" "$WORK/observe.txt"
CODE=0
evaluate "$WORK" || CODE=$?
exit "$CODE"
