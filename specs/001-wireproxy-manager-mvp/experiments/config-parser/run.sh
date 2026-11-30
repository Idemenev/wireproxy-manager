#!/bin/bash
# Эксперименты к замечанию C-03: разбор конфигурации эталонной сборкой и защита
# файлов. Ничего не устанавливает и не меняет вне временного каталога.
#
# Использование: ./run.sh [путь к эталонному бинарнику wireproxy]
# Конфигурации искусственные; рабочая конфигурация пользователя не читается.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REF="${1:-$HOME/awg-wireproxy/build/wireproxy}"
BUILD="$(mktemp -d -t config-parser)"
trap 'pkill -KILL -f "wireproxy -s -c $BUILD" 2>/dev/null; rm -rf "$BUILD"' EXIT
mkdir "$BUILD/work"

echo "macOS $(sw_vers -productVersion), $(uname -m)"
clang -dynamiclib -o "$BUILD/trace.dylib" "$HERE/trace.c" || exit 1
python3 -I "$HERE/parser.py" "$REF" "$BUILD/work" "$BUILD/trace.dylib"
[ -f "$HERE/files.py" ] && python3 -I "$HERE/files.py" "$BUILD/work"

echo
echo "leftover test processes: $(pgrep -f "wireproxy -s -c $BUILD" | wc -l | tr -d ' ')"
