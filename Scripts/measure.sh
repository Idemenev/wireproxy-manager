#!/bin/bash
# Контрольные измерения работающего приложения по методике R-17 (research.md).
#
#   Scripts/measure.sh closed reproducible|acceptance   # меню закрыто, SC-005 — SC-007
#   Scripts/measure.sh open reproducible|acceptance     # меню открыто, SC-008
#   Scripts/measure.sh flood                            # поток вывода заглушки, для сведения
#   Scripts/measure.sh quick                            # короткая проверка: один прогон 120 с
#
# Скрипт измеряет уже запущенное приложение: состояние — запуск, процесс,
# меню — готовит пользователь по quickstart.md, раздел «Измерения». Каждый
# режим — три прогона по 600 секунд; в зачёт идёт худший. Результат
# сравнивается с бюджетом и с предыдущим сохранённым замером того же режима и
# профиля и сохраняется в specs/001-wireproxy-manager-mvp/measurements/.
#
# Правило регрессии по разбросу применяется только к полным сериям из трёх
# прогонов. Режим quick проверяет бюджеты и показывает разницу с предыдущим
# коротким замером, регрессию он не объявляет. Режим flood записывает CPU и
# память для сведения: отзывчивость меню под потоком вывода он не проверяет.
#
# Для проверки самого скрипта длительность прогона и каталог результата
# задаются переменными WPM_MEASURE_SECONDS и WPM_MEASURE_DIR.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# Внутренний вход для тестов скрипта: оценить уже сохранённые прогоны, ничего не
# измеряя и не собирая.  Scripts/measure.sh --evaluate <метка> <режим> [профиль]
EVALUATE_STAMP=""
if [ "${1:-}" = "--evaluate" ]; then
    EVALUATE_STAMP="${2:-}"
    shift 2
fi

MODE="${1:-}"
PROFILE="${2:-}"
RUNS=3
SECONDS_PER_RUN=600
CPU_BUDGET=""        # проценты одного логического ядра
FOOTPRINT_BUDGET=""  # байты
CHECK_BURSTS=no

case "$MODE" in
    closed) CPU_BUDGET=0.5; FOOTPRINT_BUDGET=50000000 ;;
    open) CPU_BUDGET=3 ;;
    flood) PROFILE=reproducible ;;
    quick) PROFILE=reproducible; RUNS=1; SECONDS_PER_RUN=120; CPU_BUDGET=0.5; FOOTPRINT_BUDGET=50000000 ;;
    *) echo "usage: Scripts/measure.sh closed|open reproducible|acceptance | flood | quick" >&2; exit 64 ;;
esac
case "$PROFILE" in
    reproducible|acceptance) ;;
    *) echo "usage: Scripts/measure.sh closed|open reproducible|acceptance | flood | quick" >&2; exit 64 ;;
esac
# SC-007 проверяется по всплескам только там, где заглушка не пишет вывод.
if [ "$MODE" = closed ] && [ "$PROFILE" = reproducible ]; then CHECK_BURSTS=yes; fi

SECONDS_PER_RUN="${WPM_MEASURE_SECONDS:-$SECONDS_PER_RUN}"
OUT="${WPM_MEASURE_DIR:-$ROOT/specs/001-wireproxy-manager-mvp/measurements}"
mkdir -p "$OUT"

NAME="$MODE-$PROFILE"

field() { grep -m1 "^$2=" "$1" | cut -d= -f2-; }
# Сравнение чисел: awk возвращает 0, когда условие истинно.
holds() { awk "BEGIN { exit !($1) }"; }

app_pid() {
    local pids
    pids="$(pgrep -x WireproxyManager || true)"
    if [ "$(printf '%s\n' "$pids" | grep -c .)" -ne 1 ]; then
        echo "measure.sh: exactly one running WireproxyManager is required" >&2
        exit 2
    fi
    printf '%s\n' "$pids"
}

# Измерение: каждый прогон сохраняется в свой файл.
if [ -n "$EVALUATE_STAMP" ]; then
    STAMP="$EVALUATE_STAMP"
else
    swift build -c release --product wpm-measure >/dev/null
    MEASURE="$(swift build -c release --show-bin-path)/wpm-measure"
    BUILD_ID="$(git describe --always --dirty 2>/dev/null || echo unknown)"
    STAMP="$(date +%Y%m%d-%H%M%S)"
    for RUN in $(seq 1 "$RUNS"); do
        if [ "$RUN" -gt 1 ]; then
            echo "Run $RUN of $RUNS: prepare the application again as described in quickstart.md, then press Return."
            read -r _
        fi
        PID="$(app_pid)"
        echo "Run $RUN of $RUNS: measuring PID $PID for $SECONDS_PER_RUN s"
        "$MEASURE" sample --pid "$PID" --duration "$SECONDS_PER_RUN" --build-id "$BUILD_ID" > "$OUT/$NAME-$STAMP-run$RUN.txt"
    done
fi
SUMMARY="$OUT/$NAME-$STAMP-summary.txt"

# Оценка сохранённых прогонов.
CPUS=()
PEAKS=()
SAMPLED=()
INTERVALS=()
for RUN in $(seq 1 "$RUNS"); do
    FILE="$OUT/$NAME-$STAMP-run$RUN.txt"
    if [ ! -f "$FILE" ]; then
        echo "measure.sh: missing run file $FILE" >&2
        exit 2
    fi
    CPUS+=("$(field "$FILE" cpu_average_percent)")
    PEAKS+=("$(field "$FILE" footprint_lifetime_max_bytes)")
    SAMPLED+=("$(field "$FILE" footprint_max_sampled_bytes)")
    INTERVALS+=("$(field "$FILE" burst_min_interval_s)")
done
BUILD_ID="$(field "$OUT/$NAME-$STAMP-run1.txt" build)"
SECONDS_PER_RUN="$(field "$OUT/$NAME-$STAMP-run1.txt" duration_s)"

largest() { printf '%s\n' "$@" | sort -g | tail -1; }
smallest() { printf '%s\n' "$@" | sort -g | head -1; }
WORST_CPU="$(largest "${CPUS[@]}")"
WORST_PEAK="$(largest "${PEAKS[@]}")"
WORST_SAMPLED="$(largest "${SAMPLED[@]}")"
SPREAD_CPU="$(awk "BEGIN { printf \"%.3f\", $WORST_CPU - $(smallest "${CPUS[@]}") }")"
SPREAD_PEAK="$(( WORST_PEAK - $(smallest "${PEAKS[@]}") ))"
NUMERIC_INTERVALS="$(printf '%s\n' "${INTERVALS[@]}" | grep -E '^[0-9]+$' || true)"
WORST_INTERVAL="none"
if [ -n "$NUMERIC_INTERVALS" ]; then WORST_INTERVAL="$(printf '%s\n' "$NUMERIC_INTERVALS" | sort -g | head -1)"; fi

VERDICT=PASS
CPU_RESULT="not checked"
if [ -n "$CPU_BUDGET" ]; then
    if holds "$WORST_CPU <= $CPU_BUDGET"; then CPU_RESULT=PASS; else CPU_RESULT=FAIL; VERDICT=FAIL; fi
fi
# SC-006 — консервативная оценка, утверждённая владельцем 2026-12-04 (R-17,
# T147): к пику прибавляется вся приёмная очередь сокета вывода, 4 МиБ. Входит
# ли очередь в physical footprint, не проверялось — запас берётся всегда.
QUEUE_MARGIN=4194304
FOOTPRINT_RESULT="not checked"
WORST_PEAK_WITH_MARGIN="none"
if [ -n "$FOOTPRINT_BUDGET" ]; then
    WORST_PEAK_WITH_MARGIN="$(( WORST_PEAK + QUEUE_MARGIN ))"
    if [ "$WORST_PEAK_WITH_MARGIN" -le "$FOOTPRINT_BUDGET" ]; then
        FOOTPRINT_RESULT=PASS
    elif [ "$(( WORST_SAMPLED + QUEUE_MARGIN ))" -le "$FOOTPRINT_BUDGET" ]; then
        # Счётчик ядра выше бюджета, ежесекундные значения — нет: результат в зачёт не идёт (R-17).
        FOOTPRINT_RESULT=INDETERMINATE
        if [ "$VERDICT" = PASS ]; then VERDICT=INDETERMINATE; fi
    else
        FOOTPRINT_RESULT=FAIL; VERDICT=FAIL
    fi
fi
BURST_RESULT="not checked"
if [ "$CHECK_BURSTS" = yes ]; then
    if [ "$WORST_INTERVAL" = none ] || [ "$WORST_INTERVAL" -ge 59 ]; then BURST_RESULT=PASS; else BURST_RESULT=FAIL; VERDICT=FAIL; fi
fi

# Сравнение с предыдущим сохранённым замером того же режима и профиля. Разница
# показывается всегда. Правило регрессии — ухудшение больше разброса повторов
# предыдущего замера — применяется только к двум полным сериям из трёх
# прогонов: у одного прогона разброса нет.
PREVIOUS="$(ls "$OUT"/"$NAME"-*-summary.txt 2>/dev/null | grep -v -F "$SUMMARY" | sort | tail -1 || true)"
COMPARISON="first measurement"
DIFFERENCE="first measurement"
if [ -n "$PREVIOUS" ]; then
    PREV_RUNS="$(field "$PREVIOUS" runs)"
    PREV_CPU="$(field "$PREVIOUS" worst_cpu_average_percent)"
    PREV_CPU_SPREAD="$(field "$PREVIOUS" spread_cpu_average_percent)"
    PREV_PEAK="$(field "$PREVIOUS" worst_footprint_lifetime_max_bytes)"
    PREV_PEAK_SPREAD="$(field "$PREVIOUS" spread_footprint_lifetime_max_bytes)"
    DIFFERENCE="cpu_average_percent $(awk "BEGIN { printf \"%+.3f\", $WORST_CPU - $PREV_CPU }"), footprint_lifetime_max_bytes $(awk "BEGIN { printf \"%+d\", $WORST_PEAK - $PREV_PEAK }")"
    AGAINST="against $(basename "$PREVIOUS")"
    if [ "$RUNS" -ne 3 ] || [ "$PREV_RUNS" != 3 ]; then
        COMPARISON="$DIFFERENCE $AGAINST; regression rule not applied: it needs two full series of three runs"
    elif holds "$WORST_CPU > $PREV_CPU + $PREV_CPU_SPREAD" || holds "$WORST_PEAK > $PREV_PEAK + $PREV_PEAK_SPREAD"; then
        COMPARISON="REGRESSION: $DIFFERENCE $AGAINST; the cause must be recorded here and accepted by a person, with signature and date"
        # Регрессию принимает только человек: итог без его решения положительным не считается.
        if [ "$VERDICT" = PASS ]; then VERDICT=REGRESSION; fi
    else
        COMPARISON="no regression: $DIFFERENCE $AGAINST"
    fi
fi

# Поток вывода: CPU и память записываются для сведения. Время первого
# обновления и период обновления при открытом меню этот скрипт не измеряет.
MENU_NOTE=""
if [ "$MODE" = flood ]; then
    MENU_NOTE="NOT VERIFIED: this run records CPU and memory only; the first update time and the update period with the menu open are measured in T152"
    VERDICT=INFORMATIONAL
fi

{
    echo "mode=$MODE"
    echo "profile=$PROFILE"
    echo "date=$(date '+%Y-%m-%d %H:%M:%S')"
    echo "model=$(field "$OUT/$NAME-$STAMP-run1.txt" model)"
    echo "system=$(field "$OUT/$NAME-$STAMP-run1.txt" system)"
    echo "build=$BUILD_ID"
    echo "runs=$RUNS"
    echo "seconds_per_run=$SECONDS_PER_RUN"
    echo "cpu_average_percent_by_run=${CPUS[*]}"
    echo "footprint_lifetime_max_bytes_by_run=${PEAKS[*]}"
    echo "footprint_max_sampled_bytes_by_run=${SAMPLED[*]}"
    echo "burst_min_interval_s_by_run=${INTERVALS[*]}"
    echo "worst_cpu_average_percent=$WORST_CPU"
    echo "spread_cpu_average_percent=$SPREAD_CPU"
    echo "worst_footprint_lifetime_max_bytes=$WORST_PEAK"
    echo "spread_footprint_lifetime_max_bytes=$SPREAD_PEAK"
    echo "worst_footprint_max_sampled_bytes=$WORST_SAMPLED"
    echo "worst_burst_min_interval_s=$WORST_INTERVAL"
    echo "cpu_budget_percent=${CPU_BUDGET:-none}"
    echo "cpu_result=$CPU_RESULT"
    echo "footprint_budget_bytes=${FOOTPRINT_BUDGET:-none}"
    if [ -n "$FOOTPRINT_BUDGET" ]; then
        echo "footprint_queue_margin_bytes=$QUEUE_MARGIN"
        echo "worst_footprint_with_queue_margin_bytes=$WORST_PEAK_WITH_MARGIN"
    fi
    echo "footprint_result=$FOOTPRINT_RESULT"
    echo "burst_result=$BURST_RESULT"
    echo "comparison=$COMPARISON"
    if [ -n "$MENU_NOTE" ]; then echo "menu_responsiveness=$MENU_NOTE"; fi
    echo "verdict=$VERDICT"
} > "$SUMMARY"

if [ "$MODE" = quick ]; then
    INTERIM="$OUT/interim.md"
    if [ ! -f "$INTERIM" ]; then
        {
            echo "# Короткие промежуточные замеры"
            echo
            echo "Один прогон 120 секунд при закрытом меню (\`Scripts/measure.sh quick\`). Полные измерения — в фазе Polish."
            echo
            echo "| Дата | Сборка | CPU, % | Пик памяти, байт | SC-005 | SC-006 | Итог | Разница с предыдущим замером |"
            echo "|------|--------|--------|------------------|--------|--------|------|------------------------------|"
        } > "$INTERIM"
    fi
    echo "| $(date '+%Y-%m-%d %H:%M') | $BUILD_ID | $WORST_CPU | $WORST_PEAK | $CPU_RESULT | $FOOTPRINT_RESULT | $VERDICT | $DIFFERENCE |" >> "$INTERIM"
fi

cat "$SUMMARY"
[ "$VERDICT" = PASS ] || [ "$VERDICT" = INFORMATIONAL ]
