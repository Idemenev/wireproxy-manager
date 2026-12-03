# Общие части скриптов замеров срока (P1.1, P1.8; quickstart.md, R-12).
# Подключается через `source`; сам не запускается. Нужны переменные ROOT,
# WORK, APP и KIND (имя замера для сохранённого каталога).
#
# Приостановка wireproxy — только через `wpm-measure suspend`: экземпляр
# подтверждается записью экземпляра Manager и audit token, сигналы шлёт
# отдельный сторож, и процесс возобновляется при любом завершении скрипта,
# в том числе по SIGKILL. Связь со сторожем — через именованные каналы в WORK.

# Абсолютный путь от рабочей папки замера: команда восстановления относится
# к тем же файлам, откуда бы её ни выполнили. Подстановка вывода отрезает
# завершающие переводы строки, а они могут быть частью имени папки: после
# вывода `pwd` идёт метка, затем она и перевод строки, добавленный `pwd`,
# снимаются.
absolute_path() {
    local working
    case "$1" in
        /*) printf '%s' "$1" ;;
        *)
            working="$(pwd -P && printf x)" || return 1
            printf '%s/%s' "${working%??}" "$1"
            ;;
    esac
}

APP_DIRECTORY="${WPM_APP_DIRECTORY:-${HOME:-}/Library/Application Support/WireproxyManager}"
APP_DIRECTORY="$(absolute_path "$APP_DIRECTORY" && printf x)" || { echo "the working directory cannot be resolved" >&2; exit 2; }
APP_DIRECTORY="${APP_DIRECTORY%x}"
AVAILABLE="Wireproxy running, connection available"
UNAVAILABLE="Wireproxy running, connection unavailable"
ITEM="Check Now"
SUSPENDER=""
# Запись в канал завершившегося посредника — ошибка записи, а не завершение скрипта.
trap '' PIPE

measure_tool() {
    if [ -n "${WPM_MEASURE:-}" ]; then
        MEASURE="$WPM_MEASURE"
        # Имя без пути — та программа, которую нашёл бы запуск по `PATH`.
        case "$MEASURE" in
            */*) ;;
            *)
                MEASURE="$(type -P -- "$MEASURE" && printf x)" || not_counted "$WPM_MEASURE is not found"
                MEASURE="${MEASURE%??}"
                ;;
        esac
        MEASURE="$(absolute_path "$MEASURE" && printf x)" || not_counted "the working directory cannot be resolved"
        MEASURE="${MEASURE%x}"
        return
    fi
    (cd "$ROOT" && swift build -c release --product wpm-measure >/dev/null)
    MEASURE="$(cd "$ROOT" && swift build -c release --show-bin-path)/wpm-measure"
}

# Команда восстановления экземпляра того же каталога приложения, готовая к
# запуску из любой рабочей папки с любым `PATH`: абсолютные пути утилиты,
# которой пользовался скрипт, и каталога. Пути — в одинарных кавычках,
# одинарная кавычка внутри — '\''.
recovery_command() {
    local quote="'\\''"
    printf "'%s' suspend --app-directory '%s' --recover\n" "${MEASURE//\'/$quote}" "${APP_DIRECTORY//\'/$quote}"
}

not_counted() {
    echo "measurement NOT COUNTED: $1"
    exit 2
}

one_pid() {
    local pids
    pids="$(pgrep "$@" || true)"
    [ "$(printf '%s\n' "$pids" | grep -c .)" -eq 1 ] || return 1
    printf '%s\n' "$pids"
}

# Монотонная отметка, наносекунды.
monotonic() {
    "$MEASURE" clock | cut -d' ' -f1
}

# Ждёт, пока монотонные часы не дойдут до отметки.
wait_until() {
    local target="$1" now
    now="$(monotonic)"
    while [ "$now" -lt "$target" ]; do
        perl -e 'select(undef, undef, undef, $ARGV[0] / 1e9)' "$((target - now))"
        now="$(monotonic)"
    done
}

# Значение строки «ключ=значение» файла; последнее, если их несколько.
value_of() {
    sed -n "s/^$1=//p" "$2" 2>/dev/null | tail -1
}

# Расстояние между двумя монотонными отметками — не меньше 6 и меньше 55
# секунд: проверка, начатая либо присоединённая первым нажатием, кончилась
# (срок проверки — 5 секунд, FR-026), а плановая, назначенная от неё, ещё
# не началась (не раньше чем через 55 секунд, FR-025, FR-068).
within_plan() {
    [ -n "$1" ] && [ -n "$2" ] && [ $(($2 - $1)) -ge 6000000000 ] && [ $(($2 - $1)) -lt 55000000000 ]
}

# Нажимает Check Now при значке «соединение доступно»; вывод — в файл $1
# каталога замера, отметка начала нажатия — в PRESSED_AT.
press_check_now() {
    local output="$WORK/$1" code=0
    "$MEASURE" icon --pid "$APP" --press "$ITEM" --expect "$AVAILABLE" > "$output" 7>&- 8<&- || code=$?
    cat "$output"
    case "$code" in
        0) ;;
        2) not_counted "start when both proxies are shown as Available" ;;
        *) not_counted "the press of $ITEM did not work" ;;
    esac
    PRESSED_AT="$(value_of press_started_ns "$output")"
    [ -n "$PRESSED_AT" ] || not_counted "the press of $ITEM was not recorded"
}

# Посредник приостановки: команды — в канал to (дескриптор 7), сообщения — из канала from (дескриптор 8).
start_suspender() {
    mkfifo "$WORK/to" "$WORK/from"
    "$MEASURE" suspend --app-directory "$APP_DIRECTORY" --max "$1" < "$WORK/to" > "$WORK/from" 2>/dev/null &
    SUSPENDER=$!
    exec 7> "$WORK/to"
    exec 8< "$WORK/from"
}

# Читает сообщения посредника до строки с началом $1; не дольше $2 секунд. Печатает её значение.
expect_line() {
    local prefix="$1" seconds="$2" line
    while IFS= read -r -t "$seconds" -u 8 line; do
        printf '%s\n' "$line" >> "$WORK/suspension.txt"
        case "$line" in
            "$prefix"*) printf '%s\n' "${line#*=}"; return 0 ;;
            result=*) return 1 ;;
        esac
    done
    return 1
}

# Возобновление по команде и итог посредника; канал команд закрывается.
finish_suspender() {
    local line
    if [ -n "$SUSPENDER" ]; then
        echo resume >&7 2>/dev/null || true
        exec 7>&-
        while IFS= read -r -t 10 -u 8 line; do printf '%s\n' "$line" >> "$WORK/suspension.txt"; done
        exec 8<&-
        wait "$SUSPENDER" 2>/dev/null || true
        SUSPENDER=""
    fi
}

# Уборка при любом завершении: закрытый канал команд — возобновление процесса.
# Каталог незачтённого замера (код 2) сохраняется для разбора.
cleanup() {
    local code=$? saved
    finish_suspender
    if [ -n "${WORK:-}" ] && [ -d "$WORK" ]; then
        if [ "$code" -eq 2 ]; then
            rm -f "$WORK/to" "$WORK/from"
            saved="${HOME:-/tmp}/wpm-${KIND:-measurement}-$(date +%Y%m%d-%H%M%S)"
            mv "$WORK" "$saved" && echo "the data of the measurement are saved in $saved"
        else
            rm -rf "$WORK"
        fi
    fi
}
