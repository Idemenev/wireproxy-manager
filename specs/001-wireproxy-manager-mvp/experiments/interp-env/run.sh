#!/bin/bash
# Эксперименты к замечанию C-03 (вторая часть): подстановки go-ini, повторная
# трактовка значений эталонной сборкой и окружение процесса. Ничего не
# устанавливает и не меняет вне временного каталога.
#
# Использование: ./run.sh [путь к эталонному бинарнику] [каталог исходников]
# Конфигурации искусственные; рабочая конфигурация пользователя не читается.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REF="${1:-$HOME/awg-wireproxy/build/wireproxy}"
SRC="${2:-$HOME/awg-wireproxy}"
BUILD="$(mktemp -d -t interp-env)"
trap 'pkill -KILL -f "wireproxy -s -c $BUILD" 2>/dev/null; rm -rf "$BUILD"' EXIT
BEFORE="$(pgrep -f "wireproxy -s -c /dev/stdin" | wc -l | tr -d " ")"
mkdir "$BUILD/work"

echo "macOS $(sw_vers -productVersion), $(uname -m)"
echo "reference binary signature: $(codesign -dv "$REF" 2>&1 | grep -o 'flags=[^ ]*')"
clang -dynamiclib -o "$BUILD/trace.dylib" "$HERE/../config-parser/trace.c" || exit 1
python3 -I "$HERE/interp.py" "$REF" "$BUILD/work" "$BUILD/trace.dylib"

echo
echo "== V6. Foundation.Process передаёт дочернему процессу только заданное окружение =="
echo "$(swiftc --version 2>&1 | head -1)"
swiftc -swift-version 5 -O "$HERE/procenv.swift" -o "$BUILD/procenv" || exit 1
DYLD_FALLBACK_LIBRARY_PATH=/nonexistent GODEBUG=inittrace=0 WIREPROXY_ADMIN=127.0.0.1:1 HTTP_PROXY=http://127.0.0.1:1 "$BUILD/procenv"

echo
echo "== V5. Какие переменные окружения читает код сборки =="
python3 -I "$HERE/envaudit.py" "$SRC" ./cmd/wireproxy

echo
echo "leftover test processes: $(pgrep -f "wireproxy -s -c $BUILD" | wc -l | tr -d " ") with a file, $(( $(pgrep -f "wireproxy -s -c /dev/stdin" | wc -l | tr -d " ") - BEFORE )) with stdin"
