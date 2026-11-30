#!/bin/bash
# Прогон экспериментов к вопросу PR-010: границы записей в датаграммном сокете и
# правила обработки при потерях. Ничего не устанавливает и не меняет вне
# временного каталога.
#
# Использование: ./run.sh [путь к эталонному бинарнику wireproxy]
# Эталонный бинарник запускается только в режиме проверки конфигурации (-n) на
# публичном примере и с несуществующим путём конфигурации: туннель и порты не
# затрагиваются, рабочая конфигурация не читается.

set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REF="${1:-$HOME/awg-wireproxy/build/wireproxy}"
BUILD="$(mktemp -d -t dgram-records)"
trap 'rm -rf "$BUILD"' EXIT

echo "macOS $(sw_vers -productVersion), $(uname -m)"
echo "$(go version)"

(cd "$HERE/child" && GOTOOLCHAIN=local GOFLAGS= go build -o "$BUILD/recchild" main.go) || exit 1
python3 -I "$HERE/records.py" "$BUILD/recchild" "$REF"

echo
echo "leftover test processes: $(pgrep -f "$BUILD" | wc -l | tr -d ' ')"
