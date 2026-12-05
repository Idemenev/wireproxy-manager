#!/bin/bash
# Продолжительный прогон настоящего туннеля под нагрузкой (R-25, T151;
# quickstart.md, «Продолжительный прогон под нагрузкой»).
#
#   Scripts/soak.sh <адрес большого файла> <адрес сервиса, возвращающего адрес клиента> <новый каталог вне репозитория>
#
# Скрипт только ведёт нагрузку `curl` и записывает свидетельства. Сигналов
# Manager и wireproxy он не отправляет и ничего не восстанавливает. Ручные
# шаги — аварийное завершение Manager по проверенному PID, повторный запуск,
# Restart, окно логов — выполняет человек по подсказкам. Вердикта нет: записи
# разбирает человек по таблице quickstart.md.
#
# Отметки — монотонные, наносекунды (`wpm-measure clock`). Что записывается:
#   probe.txt     — пробный запрос через каждый прокси, старт по секундной
#                   шкале (`tick` — номер секунды от начала), срок 5 секунд:
#                   отметки начала и конца, код curl, код HTTP, число
#                   соединений, время. Секунда, на которой проба не была
#                   начата, записывается строкой `missed`: пропуск — не
#                   успешная проба. Одновременно идёт не больше 6 проб на прокси;
#   bulk.txt      — непрерывная загрузка через каждый прокси, по 60 секунд на
#                   загрузку, скорость ограничена 1 МиБ/с: отметки начала и
#                   конца, фактически полученные байты (`size_download`),
#                   число соединений, код curl. Ограничение скорости — не
#                   доказательство пропускной способности: доказательство —
#                   полученные байты;
#   crash.txt     — одно соединение загрузки длиной 5 минут, начатое за
#                   минуту до аварийного завершения Manager: полученные байты и
#                   число соединений (одно — `connects=1`);
#   processes.txt — раз в 10 секунд: управляемый wireproxy только по
#                   подтверждённой записи экземпляра (`wpm-measure instance`),
#                   Manager — PID, версия PID и время старта, его CPU и
#                   physical footprint за секунду;
#   addresses.txt — в начале каждой фазы и после восстановления управления:
#                   `different` только если оба ответа успешны (curl без
#                   ошибки, HTTP 200) и это IP-адреса по системному разбору,
#                   в нормальной форме разные; иначе `unknown` (ответы — в
#                   addresses-raw.txt);
#   steps.txt     — подсказка ручного шага и его подтверждение, а также
#                   наблюдённые события: Manager исчез, появился, wireproxy
#                   сменил экземпляр; начало фазы 2 (`phase2-started`) — после
#                   подтверждения открытия окна логов.
#
# curl запускается без пользовательской конфигурации (`-q`) и без переменных
# прокси окружения. Control-C и завершение скрипта прекращают нагрузку: циклы
# видят файл остановки, идущую загрузку завершает её обёртка — SIGTERM
# собственному непожатому потомку, пробы ограничены сроком 5 секунд.
# Сигналов Manager и wireproxy скрипт не отправляет.
#
# Каталог результата создаётся заново, 0700, без расширенного списка доступа
# (унаследованный снимается до первой записи), вне репозитория — по
# физическому пути, с раскрытыми символическими ссылками: в записях адреса и
# сведения о сети пользователя. В репозиторий переносятся только итоги разбора.
#
# Для пробы скрипта: WPM_SOAK_PHASE_SECONDS — длительность фазы (3600),
# WPM_SOAK_HTTP и WPM_SOAK_SOCKS — адреса прокси (127.0.0.1:8088,
# 127.0.0.1:1080), WPM_SOAK_PROBE_URL — адрес пробного запроса,
# WPM_SOAK_APP_DIRECTORY — каталог приложения, WPM_SOAK_UNATTENDED=1 — не
# ждать подтверждения ручных шагов, WPM_SOAK_AWAIT_SECONDS — сколько ждать
# наблюдения ручного шага (600).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=Scripts/measure-common.sh
. "$ROOT/Scripts/measure-common.sh"

# Текст без пробельных символов по краям.
trimmed() {
    local text="$1"
    text="${text#"${text%%[![:space:]]*}"}"
    printf '%s' "${text%"${text##*[![:space:]]}"}"
}

# Итог сравнения адреса через прокси с прямым: <код прямого> <ответ> <код через прокси> <ответ>.
# Код — curl, либо 22, если статус HTTP не 200. Пробельные символы
# обрезаются только по краям ответа; адреса разбирает системный парсер
# (`wpm-measure ip`), сравниваются нормальные формы; не адрес, в том числе с
# пробелом внутри, — `unknown`.
address_verdict() {
    local direct proxied
    if [ "$1" -ne 0 ] || [ "$3" -ne 0 ]; then echo unknown; return; fi
    direct="$("$MEASURE" ip "$(trimmed "$2")" 2>/dev/null)" || { echo unknown; return; }
    proxied="$("$MEASURE" ip "$(trimmed "$4")" 2>/dev/null)" || { echo unknown; return; }
    if [ "$direct" = "$proxied" ]; then echo same; else echo different; fi
}

# При подключении через `source` — только функции.
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then return 0; fi

[ "$#" -eq 3 ] || { echo "usage: Scripts/soak.sh <big file URL> <client address service URL> <new directory outside the repository>" >&2; exit 64; }
BIG="$1"
ADDRESS_SERVICE="$2"
OUT="$3"
PHASE="${WPM_SOAK_PHASE_SECONDS:-3600}"
HTTP_PROXY_ADDRESS="${WPM_SOAK_HTTP:-127.0.0.1:8088}"
SOCKS_PROXY_ADDRESS="${WPM_SOAK_SOCKS:-127.0.0.1:1080}"
PROBE_URL="${WPM_SOAK_PROBE_URL:-https://www.gstatic.com/generate_204}"
APP_DIRECTORY="${WPM_SOAK_APP_DIRECTORY:-${HOME:-}/Library/Application Support/WireproxyManager}"
AWAIT="${WPM_SOAK_AWAIT_SECONDS:-600}"
umask 077

# Каталог результата: новый, его родитель существует и по физическому пути
# не внутри репозитория.
if [ -e "$OUT" ] || [ -L "$OUT" ]; then echo "soak.sh: $OUT already exists" >&2; exit 2; fi
PARENT="$(dirname "$OUT")"
[ -d "$PARENT" ] || { echo "soak.sh: $PARENT does not exist" >&2; exit 2; }
PHYSICAL="$(cd "$PARENT" && pwd -P)"
CHECK="$PHYSICAL"
while [ "$CHECK" != "/" ]; do
    if [ -e "$CHECK/.git" ]; then echo "soak.sh: $OUT is inside a repository ($PHYSICAL)" >&2; exit 2; fi
    CHECK="$(dirname "$CHECK")"
done
OUT="$PHYSICAL/$(basename "$OUT")"
mkdir -m 700 "$OUT"
# Унаследованный расширенный список доступа снимается до первой записи.
chmod -N "$OUT"
if [ "$(ls -lde "$OUT" | wc -l)" -ne 1 ]; then
    rmdir "$OUT"
    echo "soak.sh: $OUT keeps an access control list" >&2
    exit 2
fi

measure_tool
STOP="$OUT/stop"
stopped() { [ -e "$STOP" ]; }

# Ожидание монотонной отметки отрезками не длиннее секунды: обработчик
# прерывания выполняется между ними, ожидание прекращается при остановке.
wait_until() {
    local target="$1" now left
    now="$(monotonic)"
    while [ "$now" -lt "$target" ] && ! stopped; do
        left=$((target - now))
        [ "$left" -gt 1000000000 ] && left=1000000000
        perl -e 'select(undef, undef, undef, $ARGV[0] / 1e9)' "$left"
        now="$(monotonic)"
    done
}
note() { echo "$(monotonic) $*" >> "$OUT/steps.txt"; }

# Остановка нагрузки: файл остановки, затем ожидание фоновых заданий.
# Идущие загрузки останавливают свои задания сами (`transfer`).
finish() {
    touch "$STOP" 2>/dev/null || true
    wait 2>/dev/null || true
}
trap 'note interrupted; finish; exit 130' INT TERM HUP
trap 'finish' EXIT

# curl без пользовательской конфигурации и переменных прокси окружения.
clean_curl() {
    env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY -u no_proxy -u NO_PROXY curl -q "$@"
}
via() {
    case "$1" in
        http) printf '%s\n' "-x" "http://$HTTP_PROXY_ADDRESS" ;;
        socks5) printf '%s\n' "-x" "socks5h://$SOCKS_PROXY_ADDRESS" ;;
    esac
}

# Пауза до $1 секунд, прерываемая файлом остановки.
pause() {
    local left="$1"
    while [ "$left" -gt 0 ] && ! stopped; do sleep 1; left=$((left - 1)); done
}

probe_once() {
    local proxy="$1" tick="$2" started ended line code
    started="$(monotonic)"
    line="$(clean_curl -sS -o /dev/null --noproxy '' $(via "$proxy") --max-time 5 \
        -w '%{http_code} %{num_connects} %{time_total}' "$PROBE_URL" 2>/dev/null)" && code=0 || code=$?
    ended="$(monotonic)"
    echo "probe $proxy tick=$tick start_ns=$started end_ns=$ended exit=$code http_connects_seconds=${line:-000 0 0}" >> "$OUT/probe.txt"
}

# Пробы по секундной шкале от общего начала: каждая секунда — одна проба либо строка `missed`.
probe_loop() {
    local proxy="$1" tick=0 due now
    while ! stopped; do
        wait_until "$((PROBES_START + tick * 1000000000))"
        stopped && break
        now="$(monotonic)"
        due="$(( (now - PROBES_START) / 1000000000 ))"
        while [ "$tick" -lt "$due" ]; do
            echo "missed $proxy tick=$tick at_ns=$now" >> "$OUT/probe.txt"
            tick=$((tick + 1))
        done
        probe_once "$proxy" "$tick" &
        tick=$((tick + 1))
    done
    wait
}

# Загрузка: curl — дочерний процесс обёртки на perl, которая сама его
# пожинает (`waitpid` с WNOHANG) и при остановке отправляет ему SIGTERM, есть
# ли данные или нет. Перед `exec` потомок возвращает SIGTERM обработку по
# умолчанию: игнорирование, унаследованное от вызывающей оболочки
# (`trap '' TERM`), не должно мешать остановке. Сигнал уходит, только пока потомок не пожат: его PID
# занят, поэтому сигнал не может попасть в другой процесс. Сигналов Manager и
# wireproxy нет. Полученные байты — `size_download` curl.
transfer() {
    local kind="$1" proxy="$2" limit="$3" started ended code=0 result line
    result="$(mktemp "$OUT/.curl-$kind-$proxy-XXXXXX")"
    started="$(monotonic)"
    perl -MPOSIX=:sys_wait_h -MTime::HiRes=sleep -e '
        my ($stop, @command) = @ARGV;
        defined(my $pid = fork) or exit 127;
        if (!$pid) { $SIG{TERM} = "DEFAULT"; exec @command or exit 127 }
        my $sent = 0;
        while (waitpid($pid, WNOHANG) == 0) {
            if (!$sent && -e $stop) { kill "TERM", $pid; $sent = 1 }
            sleep 0.2;
        }
        exit(($? & 127) ? 128 + ($? & 127) : $? >> 8);
    ' "$STOP" env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY -u no_proxy -u NO_PROXY \
        curl -q -sS --noproxy '' $(via "$proxy") --limit-rate 1M --max-time "$limit" -o /dev/null \
        -w '%{size_download} %{num_connects} %{time_total}' "$BIG" > "$result" 2>/dev/null || code=$?
    ended="$(monotonic)"
    line="$(cat "$result")"
    rm -f "$result"
    echo "$kind $proxy start_ns=$started end_ns=$ended exit=$code bytes_connects_seconds=${line:-none}$(stopped && echo ' stopped')" \
        >> "$OUT/$kind.txt"
}

bulk_loop() {
    while ! stopped; do transfer bulk "$1" 60; done
}

# Управляемый wireproxy — только по подтверждённой записи экземпляра.
instance() {
    "$MEASURE" instance --app-directory "$APP_DIRECTORY" 2>/dev/null | tr '\n' ' ' || true
}

process_loop() {
    local managers identities sample pid
    while ! stopped; do
        managers="$(pgrep -x WireproxyManager | tr '\n' ' ' || true)"
        identities=""
        for pid in $managers; do identities+="[$("$MEASURE" identity --pid "$pid" 2>/dev/null | tr '\n' ' ' || true)]"; done
        sample=""
        if [ "$(echo "$managers" | wc -w)" -eq 1 ]; then
            sample="$("$MEASURE" sample --pid "${managers// /}" --duration 1 2>/dev/null \
                | grep -E '^(cpu_average_percent|footprint_lifetime_max_bytes)=' | tr '\n' ' ' || true)"
        fi
        echo "$(monotonic) wireproxy: $(instance)manager: ${identities:-none} $sample" >> "$OUT/processes.txt"
        pause 9
    done
}

# Ответ сервиса адреса: ADDRESS_CODE — код curl либо 22 при статусе HTTP не
# 200, ADDRESS_STATUS — статус, ADDRESS_BODY — тело.
query_address() {
    local out
    ADDRESS_CODE=0
    out="$(clean_curl -sS "$@" --max-time 10 -w '\n%{http_code}' "$ADDRESS_SERVICE" 2>/dev/null)" || ADDRESS_CODE=$?
    ADDRESS_STATUS="${out##*$'\n'}"
    ADDRESS_BODY="${out%$'\n'*}"
    [ "$out" = "$ADDRESS_STATUS" ] && ADDRESS_BODY=""
    if [ "$ADDRESS_CODE" -eq 0 ] && [ "$ADDRESS_STATUS" != 200 ]; then ADDRESS_CODE=22; fi
}

# Адрес клиента через каждый прокси и напрямую.
addresses() {
    local moment="$1" direct_code direct http_code http socks_code socks raw
    query_address --noproxy '*'
    direct_code="$ADDRESS_CODE" direct="$ADDRESS_BODY" raw="direct=$ADDRESS_CODE/$ADDRESS_STATUS/$ADDRESS_BODY"
    query_address --noproxy '' $(via http)
    http_code="$ADDRESS_CODE" http="$ADDRESS_BODY" raw+=" http=$ADDRESS_CODE/$ADDRESS_STATUS/$ADDRESS_BODY"
    query_address --noproxy '' $(via socks5)
    socks_code="$ADDRESS_CODE" socks="$ADDRESS_BODY" raw+=" socks5=$ADDRESS_CODE/$ADDRESS_STATUS/$ADDRESS_BODY"
    echo "$(monotonic) $moment $raw" >> "$OUT/addresses-raw.txt"
    echo "$(monotonic) $moment http=$(address_verdict "$direct_code" "$direct" "$http_code" "$http") socks5=$(address_verdict "$direct_code" "$direct" "$socks_code" "$socks")" \
        | tee -a "$OUT/addresses.txt"
}

# Подсказка ручного шага: отметки подсказки и подтверждения.
step() {
    echo
    echo ">>> $1"
    note "step $2 prompted"
    if [ "${WPM_SOAK_UNATTENDED:-}" != 1 ]; then
        echo "    Press Return when done."
        read -r _ < /dev/tty
    fi
    note "step $2 confirmed"
}

# Ждёт наблюдения: условие $2 (функция), не дольше AWAIT секунд; отметка — `observed` либо `not-observed`.
observe() {
    local name="$1" check="$2" left="$AWAIT"
    while ! "$check"; do
        if [ "$left" -le 0 ] || stopped; then note "not-observed $name"; return 1; fi
        sleep 1
        left=$((left - 1))
    done
    note "observed $name"
}
manager_absent() { ! pgrep -x WireproxyManager > /dev/null; }
manager_present() { pgrep -x WireproxyManager > /dev/null; }
instance_confirmed() { instance | grep -q 'instance=confirmed'; }
instance_changed() { local now; now="$(instance)"; [[ "$now" == *instance=confirmed* && "$now" != "$BEFORE_RESTART" ]]; }

at() {
    # Ждёт, пока с начала прогона не пройдёт $1 секунд.
    wait_until "$((START + $1 * 1000000000))"
}

START="$(monotonic)"
echo "$START start phase_s=$PHASE probe_url=$PROBE_URL http=$HTTP_PROXY_ADDRESS socks5=$SOCKS_PROXY_ADDRESS" > "$OUT/steps.txt"
echo "soak.sh: records in $OUT"
addresses phase1-start
PROBES_START="$(monotonic)"
for proxy in http socks5; do
    probe_loop "$proxy" &
    bulk_loop "$proxy" &
done
process_loop &

at $((PHASE * 29 / 60))
transfer crash http 300 &
note crash-transfer-started
at $((PHASE * 30 / 60))
step "Crash Manager now, by its verified PID: run 'pgrep -lx WireproxyManager', check the path with 'ps -p <PID> -o pid=,command=', then 'kill -9 <PID>'." manager-killed
observe manager-gone manager_absent || true
# Две минуты без Manager — от наблюдённого исчезновения.
wait_until "$(( $(monotonic) + 120 * 1000000000 * PHASE / 3600 ))"
step "Start Manager again: open build/WireproxyManager.app. Confirm the state Running and the line 'Wireproxy logs unavailable until process restart.'" manager-restarted
observe manager-back manager_present || true
observe instance-recovered instance_confirmed || true
addresses after-recovery
at "$PHASE"
BEFORE_RESTART="$(instance)"
step "Boundary: choose Restart in the menu now." restart-chosen
observe instance-replaced instance_changed || true
step "Phase 2: open View Logs and keep the log window open until the end." log-window-opened
# Фаза 2 — полная фаза с открытым окном логов: от подтверждения его открытия.
# Отметки Restart и смены экземпляра для разбора границы записаны выше.
PHASE2_START="$(monotonic)"
note phase2-started
addresses phase2-start
wait_until "$((PHASE2_START + PHASE * 1000000000))"

note end
finish
echo "soak.sh: done; records in $OUT"
