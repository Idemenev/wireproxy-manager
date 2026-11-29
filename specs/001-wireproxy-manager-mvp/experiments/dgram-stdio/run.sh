#!/bin/bash
# Прогон экспериментов с датаграммным сокетом в роли stdout и stderr дочернего
# процесса. Ничего не устанавливает и не меняет вне временного каталога.
#
# Использование: ./run.sh [путь к эталонному бинарнику wireproxy]
# Эталонный бинарник запускается только в режиме проверки конфигурации (-n) и с
# несуществующим путём конфигурации: туннель и порты не затрагиваются.

set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REF="${1:-$HOME/awg-wireproxy/build/wireproxy}"
BUILD="$(mktemp -d -t dgram-stdio)"
REPORT="$BUILD/report.json"
trap 'rm -rf "$BUILD"' EXIT

echo "macOS $(sw_vers -productVersion), $(uname -m)"
echo "$(swiftc --version 2>&1 | head -1)"
echo "$(go version)"
echo

(cd "$HERE/child" && GOTOOLCHAIN=local GOFLAGS= go build -o "$BUILD/logchild" main.go) || exit 1
swiftc -swift-version 5 -O "$HERE/parent/main.swift" -o "$BUILD/sockparent" || exit 1
CHILD="$BUILD/logchild"
PARENT="$BUILD/sockparent"

show_report() {
    python3 -I -c '
import json, sys
r = json.load(open(sys.argv[1]))
print("child report: attempted %d, ok %d, errors %s, first errors %s, first error at write %d, longest write %.2f ms, all writes %.1f ms, finished: %s" % (
    r["attempted"], r["ok"], r["errors"] or "none", r["firstErrorsInOrder"] or "none",
    r["firstErrorAtWrite"], r["maxWriteMs"], r["totalWriteMs"], r["finished"] or "not finished"))
if r.get("fds"): print("child descriptors:", " ".join(r["fds"]))
' "$REPORT"
}

case_() { echo; echo "== $1 =="; rm -f "$REPORT"; }

case_ "C1. Обычная работа: 20 записей, родитель читает"
"$PARENT" child="$CHILD" report="$REPORT" sndbuf=131072 rcvbuf=4194304 -- -mode steady -n 20 -interval 10ms
show_report

case_ "C2. Корректная остановка по SIGINT через 1 секунду"
"$PARENT" child="$CHILD" report="$REPORT" sndbuf=131072 rcvbuf=4194304 duration=1 show=1 -- -mode steady -n 0 -interval 50ms
show_report

case_ "C3. Приёмный буфер заполнен, родитель не читает, буферы по умолчанию: 1000 записей по 100 байт"
"$PARENT" child="$CHILD" report="$REPORT" mode=noread show=0 -- -mode burst -n 1000 -size 100
show_report

case_ "C4. То же с приёмным буфером 4 МиБ: 60000 записей по 100 байт"
"$PARENT" child="$CHILD" report="$REPORT" mode=noread rcvbuf=4194304 show=0 -- -mode burst -n 60000 -size 100
show_report

case_ "C5. Приёмный буфер заполнен, дескриптор дочернего процесса неблокирующий: 1000 записей"
"$PARENT" child="$CHILD" report="$REPORT" mode=noread nonblock=1 show=0 -- -mode burst -n 1000 -size 100
show_report

case_ "C6. Размер датаграммы, буфер отправки по умолчанию: записи 100, 2048, 2049, 3000, 100 байт"
"$PARENT" child="$CHILD" report="$REPORT" show=5 -- -mode sizes -sizes 100,2048,2049,3000,100
show_report

case_ "C7. Размер датаграммы, буфер отправки 131072: записи 100, 65536, 131072, 131073, 200000, 100 байт"
"$PARENT" child="$CHILD" report="$REPORT" sndbuf=131072 rcvbuf=4194304 show=6 -- -mode sizes -sizes 100,65536,131072,131073,200000,100
show_report

case_ "C8. Строка, записанная тремя вызовами Write"
"$PARENT" child="$CHILD" report="$REPORT" sndbuf=131072 -- -mode fragments
show_report

case_ "C9. Родитель жив, но закрыл свой конец сокета; через 1,5 секунды SIGINT"
"$PARENT" child="$CHILD" report="$REPORT" mode=closepeer duration=1.5 -- -mode steady -n 0 -interval 50ms
show_report

case_ "C10. Аварийное завершение родителя (SIGKILL самому себе)"
OUT="$("$PARENT" child="$CHILD" report="$REPORT" mode=crash sndbuf=131072 rcvbuf=4194304 -- -mode steady -n 0 -interval 50ms 2>&1)"
echo "parent exit status: $? (137 = SIGKILL)"
PID="$(echo "$OUT" | sed -n 's/^CHILD_PID=//p')"
sleep 2
if kill -0 "$PID" 2>/dev/null; then echo "через 2 с после гибели родителя: дочерний процесс $PID жив, его родитель теперь PID $(ps -o ppid= -p "$PID" | tr -d ' ')"; else echo "дочерний процесс не найден"; fi
show_report
sleep 1
echo "ещё через 1 с:"; show_report
kill -INT "$PID" 2>/dev/null
sleep 1
if kill -0 "$PID" 2>/dev/null; then echo "после SIGINT: процесс всё ещё жив"; kill -KILL "$PID"; else echo "после SIGINT: процесс завершился"; fi
show_report

case_ "C11. Дескрипторы дочернего процесса: датаграммный сокет"
"$PARENT" child="$CHILD" report="$REPORT" show=0 -- -mode fds
show_report
case_ "C12. Дескрипторы дочернего процесса: обычный канал (контроль)"
"$PARENT" child="$CHILD" report="$REPORT" sink=pipe show=0 -- -mode fds
show_report

case_ "C13. Утечка дескрипторов у родителя: 200 запусков подряд"
"$PARENT" child="$CHILD" report="$REPORT" cycles=200 sndbuf=131072 rcvbuf=4194304 show=0 -- -mode burst -n 3 -size 100

case_ "C17. Нагрузка: 200000 записей по 100 байт подряд, родитель читает раз в 10 мс"
"$PARENT" child="$CHILD" report="$REPORT" sndbuf=131072 rcvbuf=4194304 show=0 -- -mode burst -n 200000 -size 100
show_report

case_ "C18. Принудительная остановка: дочерний процесс получает SIGKILL от эксперимента"
"$PARENT" child="$CHILD" report="$REPORT" sndbuf=131072 rcvbuf=4194304 forcekill=1 duration=0.5 show=0 -- -mode steady -n 0 -interval 50ms

if [ -x "$REF" ]; then
    case_ "C14. Эталонный бинарник: несуществующий путь конфигурации"
    "$PARENT" child="$REF" sndbuf=131072 rcvbuf=4194304 -- -c /nonexistent-dir/none.conf
    EXAMPLE="$(dirname "$(dirname "$REF")")/examples/awg.conf.example"
    if [ -f "$EXAMPLE" ]; then
        case_ "C15. Эталонный бинарник: проверка публичного примера конфигурации, поданного через stdin"
        "$PARENT" child="$REF" stdin="$EXAMPLE" sndbuf=131072 rcvbuf=4194304 -- -n -c /dev/stdin
    fi
    case_ "C16. Эталонный бинарник: приёмная очередь заполнена до запуска, родитель не читает"
    "$PARENT" child="$REF" mode=noread prefill=1 show=0 -- -c /nonexistent-dir/none.conf
else
    echo; echo "Эталонный бинарник не найден: $REF — случаи C14–C16 пропущены"
fi

echo
echo "leftover test processes: $(pgrep -f "$BUILD" | wc -l | tr -d ' ')"
