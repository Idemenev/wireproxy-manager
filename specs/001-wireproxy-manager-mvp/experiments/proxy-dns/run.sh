#!/bin/bash
# Эксперимент к решению R-12: уходит ли имя хоста в локальный прокси и есть ли
# запрос к системному DNS при URLSession с ProxyConfiguration.
#
# Запросы идут только к случайному имени в зоне .invalid. Журнал системного
# резолвера читается командой log show; она доступна учётной записи из группы
# admin без повышения прав. Из журнала берётся только число записей с PID
# экспериментальной программы.

set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
BUILD="$(mktemp -d -t proxy-dns)"
trap 'rm -rf "$BUILD"' EXIT

echo "macOS $(sw_vers -productVersion), $(uname -m)"
echo "$(swiftc --version 2>&1 | head -1)"
swiftc -swift-version 5 -O "$HERE/main.swift" -o "$BUILD/dnsprobe" || exit 1

n=0
for mode in direct http socks down direct; do
    n=$((n + 1))
    echo
    echo "== N$n. mode: $mode =="
    OUT="$("$BUILD/dnsprobe" "$mode" 2>&1)"
    echo "$OUT"
    PID="$(echo "$OUT" | sed -n 's/^pid \([0-9]*\),.*/\1/p')"
    sleep 2
    COUNT="$(/usr/bin/log show --last 20s --style compact \
        --predicate "process == \"mDNSResponder\" AND eventMessage CONTAINS \"client pid: $PID \"" 2>/dev/null \
        | grep -c "client pid: $PID ")"
    echo "system resolver log entries for this pid: $COUNT"
done
