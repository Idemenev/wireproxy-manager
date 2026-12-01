#!/bin/bash
# Собирает build/WireproxyManager.app из результата `swift build -c release`
# и подписывает его с hardened runtime без entitlements (R-01, R-22).
# Последняя строка вывода — флаги подписи для ранней проверки 1 (quickstart.md).

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PRODUCT="WireproxyManagerApp"
APP="$ROOT/build/WireproxyManager.app"

swift build -c release --product "$PRODUCT"
BINARY="$(swift build -c release --show-bin-path)/$PRODUCT"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$ROOT/App/Info.plist" "$APP/Contents/Info.plist"
cp "$BINARY" "$APP/Contents/MacOS/WireproxyManager"

# Локальная подпись без сертификата; `--options runtime` включает hardened runtime.
# Параметр --entitlements не передаётся: дополнительных прав у приложения нет.
codesign --force --sign - --options runtime "$APP"

echo "$APP"
codesign -dv --verbose=2 "$APP" 2>&1 | grep -o 'flags=[^ ]*'
