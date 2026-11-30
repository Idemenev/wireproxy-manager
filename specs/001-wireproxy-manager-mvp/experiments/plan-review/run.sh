#!/bin/bash
# Эксперименты к оставшимся замечаниям ревью плана: M-01 (учётные данные
# работающего экземпляра), M-03 (наблюдение за соединениями), M-05 (источники
# измерений). Ничего не устанавливает и не меняет вне временного каталога.
#
# Использование: ./run.sh [путь к эталонному бинарнику wireproxy]
# Конфигурация искусственная; рабочая конфигурация не читается; туннель не
# поднимается.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REF="${1:-$HOME/awg-wireproxy/build/wireproxy}"
BUILD="$(mktemp -d -t plan-review)"
trap 'rm -rf "$BUILD"' EXIT

echo "macOS $(sw_vers -productVersion), $(uname -m), $(sysctl -n hw.model)"
echo "$(swiftc --version 2>&1 | head -1)"
swiftc -swift-version 5 -O "$HERE/../signal-identity/main.swift" -o "$BUILD/sigtool" || exit 1
swiftc -swift-version 5 -O "$HERE/gauge.swift" -o "$BUILD/gauge" || exit 1

echo
echo "== M-01. Учётные данные из окружения работающего процесса =="
python3 -I "$HERE/recover.py" "$REF" "$BUILD/sigtool"

echo
echo "== M-05. Источники измерений =="
python3 -I "$HERE/gauge.py" "$BUILD/gauge"

echo
echo "== M-03. Наблюдение за обменом процесса по типу интерфейса =="
python3 -I "$HERE/netwatch.py"
