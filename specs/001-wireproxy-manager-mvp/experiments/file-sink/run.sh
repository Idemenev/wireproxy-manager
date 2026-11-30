#!/bin/bash
# Эксперименты с прямой записью stdout и stderr в обычный файл. Ничего не
# устанавливает и не меняет вне временного каталога.
#
# Использование: ./run.sh [путь к эталонному бинарнику wireproxy]
# Эталонный бинарник запускается только с несуществующим путём конфигурации.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REF="${1:-$HOME/awg-wireproxy/build/wireproxy}"
BUILD="$(mktemp -d -t file-sink)"
trap 'hdiutil detach "$BUILD/work/cap" >/dev/null 2>&1; rm -rf "$BUILD"' EXIT
mkdir "$BUILD/work"

echo "macOS $(sw_vers -productVersion), $(uname -m)"
echo "$(swiftc --version 2>&1 | head -1)"
echo "$(go version)"
(cd "$HERE/../dgram-stdio/child" && GOTOOLCHAIN=local GOFLAGS= go build -o "$BUILD/logchild" main.go) || exit 1
swiftc -swift-version 5 -O "$HERE/procfile.swift" -o "$BUILD/procfile" || exit 1

python3 -I "$HERE/filesink.py" "$BUILD/logchild" "$BUILD/work" "$REF"

echo
echo "== F11. Foundation.Process с дескриптором файла и усечение во время записи =="
"$BUILD/procfile" "$BUILD/logchild" "$BUILD/work/f11.log"

echo
echo "leftover test processes: $(pgrep -f "$BUILD" | wc -l | tr -d ' ')"
