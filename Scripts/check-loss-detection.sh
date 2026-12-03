#!/bin/bash
# Предел автоматического обнаружения потери соединения на настоящих часах
# (SC-004, R-12; quickstart.md, одноимённый раздел).
#
#   caffeinate -i Scripts/check-loss-detection.sh
#
# Запускается при состоянии `Running` не раньше чем через минуту после Start
# или Restart, когда оба прокси показаны `Available`. Около полутора минут
# нельзя трогать мышь, клавиатуру, меню и настройки приложения: меню
# открывается само.
#   1. Подготовка — два нажатия Check Now с промежутком 6 секунд. Первое
#      начинает проверку либо присоединяется к идущей (FR-068); через 6 секунд
#      проверки в полёте нет (срок — 5 секунд, FR-026), а следующая плановая —
#      не раньше чем через 55 секунд. Поэтому второе нажатие (P) начинает новую
#      проверку, и следующая плановая — через 60 секунд от него (FR-025). Это
#      логика планировщика, проверенная автоматическими тестами; замер её не
#      доказывает, а измеряет время реакции настоящего приложения.
#   2. Через 6 секунд после P, когда подготовительная проверка кончилась,
#      скрипт читает значок — он должен показывать «соединение доступно», —
#      и приостанавливает wireproxy (`wpm-measure suspend`); момент S.
#   3. Ждёт значка «соединение недоступно»; наблюдение отсчитывается от
#      подтверждённой остановки — с тем же моментом, что и критерий FAIL;
#      монотонные наносекунды.
#   4. До возобновления читает строки меню: каждый прокси записи экземпляра
#      должен быть `Unavailable` с причиной `Connection timed out`.
#
# Итог и код завершения:
#   0  PASS — значок сменился не позже чем через 66 секунд после P. Смену
#      вызывает плановая проверка в P + 60 с, и её момент не зависит от момента
#      потери; худшая потеря — сразу после окончания проверки P, не раньше P.
#      Поэтому 66 секунд от P покрывают худшую фазу периода;
#   1  FAIL — наблюдение, начатое позже 66 секунд после подтверждённой
#      остановки wireproxy (`stopped_seen_at_ns`), смены значка ещё не видело:
#      нарушение для фактической потери. Остановка наступила между отправкой
#      SIGSTOP и её подтверждением, поэтому отсчёт от отправки опоздания не
#      доказывает;
#   2  NOT COUNTED — замер недостоверен; его повторяют. В том числе: значок
#      сменился позже 66 секунд после P, но не позже 66 секунд после S;
#      наблюдение без результата начато позже 66 секунд после S, но не позже
#      66 секунд после подтверждённой остановки;
#      значок сменился раньше P + 60 с — его сменила не плановая проверка
#      (основание отбраковки, а не доказательство фазы); фактические
#      интервалы подготовки вышли за запланированные. Каталог замера
#      сохраняется в домашнем каталоге, путь печатается;
#   3  значок прочитать нельзя: применяется запасной способ R-12.
#
# Приостанавливается только экземпляр из записи экземпляра Manager, по audit
# token; возобновление гарантирует сторож, не позже 90 секунд после
# приостановки. Замер требует, чтобы никто другой не управлял приостановкой
# wireproxy. Если убиты и скрипт, и посредник, и сторож, процесс возобновляет
# `wpm-measure suspend --app-directory <каталог замера> --recover`; готовую
# команду печатает предупреждение `WARNING`.

set -euo pipefail

LIMIT_MS=66000
LIMIT_NS=66000000000
BUDGET_MS=80000
MAX_SUSPEND=90
PREPARATION_GAP_NS=6000000000
SETTLE_NS=6000000000
PERIOD_NS=60000000000
KIND=loss

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=measure-common.sh
. "$ROOT/Scripts/measure-common.sh"

# Вердикт по сохранённым файлам замера: prepare.txt, suspension.txt,
# observe.txt, identity-before.txt, identity-after.txt.
evaluate() {
    local directory="$1" verdict first second available suspended stopped late changed elapsed after_preparation
    grep -q '^suspended_at_ns=' "$directory/suspension.txt" 2>/dev/null || not_counted "the suspension of wireproxy was not confirmed"
    if ! grep -qx 'resumed=confirmed' "$directory/suspension.txt" 2>/dev/null; then
        echo "WARNING: the resumption of wireproxy was not confirmed; run: $(recovery_command)"
        not_counted "the resumption of wireproxy was not confirmed"
    fi
    grep -qx 'resumed_by=command' "$directory/suspension.txt" || not_counted "wireproxy was resumed during the measurement"
    # Запланированные интервалы — по фактическим монотонным отметкам: задержки
    # самого инструмента не должны менять условия замера.
    first="$(value_of first_press_ns "$directory/prepare.txt")"
    second="$(value_of second_press_ns "$directory/prepare.txt")"
    available="$(value_of available_read_ns "$directory/prepare.txt")"
    suspended="$(value_of suspended_at_ns "$directory/suspension.txt")"
    within_plan "$first" "$second" || not_counted "the second preparatory press was not 6 to 55 s after the first"
    within_plan "$second" "$suspended" || not_counted "wireproxy was not suspended 6 to 55 s after the preparatory press"
    [ -n "$available" ] && [ "$available" -ge $((second + SETTLE_NS)) ] && [ "$available" -le "$suspended" ] \
        || not_counted "the icon was not read as available between the end of the preparatory check and the suspension"
    cmp -s "$directory/identity-before.txt" "$directory/identity-after.txt" || not_counted "Manager is not the same instance"
    # Наблюдение отсчитывается от подтверждённой остановки: тогда оно кончается
    # не раньше, чем опоздание может быть доказано.
    stopped="$(value_of stopped_seen_at_ns "$directory/suspension.txt")"
    [ -n "$stopped" ] || not_counted "the stop of wireproxy was not confirmed"
    [ "$(value_of since_ns "$directory/observe.txt")" = "$stopped" ] || not_counted "the observation was not counted from the confirmed stop of wireproxy"
    verdict="$(sed -n 's/^verdict=//p' "$directory/observe.txt" 2>/dev/null | tail -1)"
    case "$verdict" in
        FAIL)
            # Опоздание доказано только наблюдением, начатым позже 66 секунд
            # после подтверждённой остановки.
            late="$(awk -v limit="$((stopped + LIMIT_NS))" '$1 == "observation" && $4 == "content=incomplete" {
                split($2, start, "="); if (start[2] + 0 > limit + 0) { print start[2]; exit } }' "$directory/observe.txt")"
            [ -n "$late" ] || not_counted "no observation without the result began more than $LIMIT_MS ms after the confirmed stop of wireproxy"
            echo "the icon did not change to unavailable within $LIMIT_MS ms after the confirmed stop of wireproxy: FAIL"
            return 1
            ;;
        PASS) ;;
        *) not_counted "$(sed -n 's/^reason=//p' "$directory/observe.txt" 2>/dev/null | tail -1)" ;;
    esac
    grep -qx 'menu_complete=yes' "$directory/observe.txt" || not_counted "not every proxy of the instance record shows Unavailable with \"Connection timed out\""
    # Конец наблюдения, увидевшего смену значка.
    changed="$(sed -n 's/^observation start_ns=[0-9]* end_ns=\([0-9]*\) content=complete.*/\1/p' "$directory/observe.txt" | head -1)"
    [ -n "$changed" ] || not_counted "no observation saw the change of the icon"
    [ "$changed" -ge $((second + PERIOD_NS)) ] \
        || not_counted "the icon changed before the periodic check due 60 s after the preparatory press: another check changed it"
    after_preparation=$((changed - second))
    [ "$after_preparation" -le "$LIMIT_NS" ] \
        || not_counted "the icon changed ${after_preparation} ns after the preparatory press: within $LIMIT_MS ms of the suspension, but the worst phase is not covered"
    elapsed="$(value_of elapsed_ns "$directory/observe.txt")"
    echo "icon changed to unavailable within ${after_preparation} ns of the preparatory press (${elapsed} ns of the confirmed stop); limit $LIMIT_MS ms: PASS"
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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wpm-loss.XXXXXX")"
"$MEASURE" identity --pid "$APP" > "$WORK/identity-before.txt" || not_counted "Manager cannot be identified"

# До приостановки значок читается и показывает «соединение доступно».
CODE=0
CURRENT="$("$MEASURE" icon --pid "$APP")" || CODE=$?
if [ "$CODE" -eq 3 ]; then
    printf '%s\n' "$CURRENT"
    echo "check-loss-detection.sh: the status icon cannot be read; use the fallback of R-12" >&2
    exit 3
fi
printf '%s\n' "$CURRENT" | grep -qx "icon_description=$AVAILABLE" || not_counted "start when both proxies are shown as Available"

# Шаг 1. Подготовка: два нажатия с промежутком 6 секунд.
press_check_now press-1.txt
echo "first_press_ns=$PRESSED_AT" >> "$WORK/prepare.txt"
wait_until "$((PRESSED_AT + PREPARATION_GAP_NS))"
press_check_now press-2.txt
PREPARED="$PRESSED_AT"
echo "second_press_ns=$PREPARED" >> "$WORK/prepare.txt"

# Шаг 2. Посредник готов заранее; через 6 секунд после P — чтение значка и приостановка.
start_suspender "$MAX_SUSPEND"
expect_line "ready" 10 > /dev/null || not_counted "the suspension could not start: $(tail -2 "$WORK/suspension.txt" 2>/dev/null | tr '\n' ' ')"
wait_until "$((PREPARED + SETTLE_NS))"
READ_AT="$(monotonic)"
"$MEASURE" icon --pid "$APP" > "$WORK/icon-before-suspension.txt" 7>&- 8<&- || true
grep -qx "icon_description=$AVAILABLE" "$WORK/icon-before-suspension.txt" || not_counted "the icon was not available before the suspension"
echo "available_read_ns=$READ_AT" >> "$WORK/prepare.txt"
echo stop >&7
expect_line "suspended_at_ns=" 5 > /dev/null || not_counted "the suspension of wireproxy was not confirmed"
STOPPED="$(expect_line "stopped_seen_at_ns=" 5)" || not_counted "the stop of wireproxy was not confirmed"

# Шаг 3. Ожидание значка.
echo "wireproxy is suspended; waiting for the icon of WireproxyManager (PID $APP)"
CODE=0
"$MEASURE" observe --pid "$APP" --app-directory "$APP_DIRECTORY" --since-ns "$STOPPED" --wait "$UNAVAILABLE" \
    --limit-ms "$LIMIT_MS" --budget-ms "$BUDGET_MS" > "$WORK/observe.txt" 7>&- 8<&- || CODE=$?
if [ "$CODE" -eq 3 ]; then
    cat "$WORK/observe.txt"
    echo "check-loss-detection.sh: the status icon cannot be read; use the fallback of R-12" >&2
    exit 3
fi

# Шаг 4. Возобновление и итог.
finish_suspender
"$MEASURE" identity --pid "$APP" > "$WORK/identity-after.txt" || true
cat "$WORK/prepare.txt" "$WORK/suspension.txt" "$WORK/observe.txt"
CODE=0
evaluate "$WORK" || CODE=$?
exit "$CODE"
