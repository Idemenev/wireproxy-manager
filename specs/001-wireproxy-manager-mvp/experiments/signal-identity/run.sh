#!/bin/bash
# Эксперименты к замечанию C-02: сигнал по audit token и опознание процесса.
# Ничего не устанавливает и не меняет вне временного каталога; сигналы
# получают только тестовые процессы, запущенные этим скриптом.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
BUILD="$(mktemp -d -t signal-identity)"
trap 'pkill -KILL -f "$BUILD/logchild" 2>/dev/null; rm -rf "$BUILD"' EXIT

echo "macOS $(sw_vers -productVersion), $(uname -m); SDK $(xcrun --show-sdk-version)"
echo "$(swiftc --version 2>&1 | head -1)"
echo "$(go version)"
echo "declared in the public SDK header: $(grep -c 'proc_signal_with_audittoken' "$(xcrun --show-sdk-path)/usr/include/libproc.h") line(s) in libproc.h"
(cd "$HERE/../dgram-stdio/child" && GOTOOLCHAIN=local GOFLAGS= go build -o "$BUILD/logchild" main.go) || exit 1
swiftc -swift-version 5 -O "$HERE/main.swift" -o "$BUILD/sigtool" || exit 1
cp "$BUILD/sigtool" "$BUILD/sigtool-hardened"
codesign --force --sign - --options runtime "$BUILD/sigtool-hardened" 2>/dev/null
echo "hardened copy: $(codesign -dv "$BUILD/sigtool-hardened" 2>&1 | grep -o 'flags=[^ ]*')"

python3 -I "$HERE/identity.py" "$BUILD/sigtool" "$BUILD/logchild" "$BUILD/sigtool-hardened"

echo
echo "leftover test processes: $(pgrep -f "$BUILD/logchild" | wc -l | tr -d ' ')"
