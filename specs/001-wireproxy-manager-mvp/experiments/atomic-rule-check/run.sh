#!/bin/bash
# Проверка правила обработки датаграмм (R-24) и его усиления: контрпримеры и
# случайная модель писателя. Ничего не меняет вне временного каталога.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
BUILD="$(mktemp -d -t atomic-rule-check)"
trap 'rm -rf "$BUILD"' EXIT
echo "macOS $(sw_vers -productVersion), $(uname -m)"
echo "$(go version)"
(cd "$HERE/child" && GOTOOLCHAIN=local GOFLAGS= go build -o "$BUILD/panicchild" main.go) || exit 1
python3 -I "$HERE/check.py" "$BUILD/panicchild"
