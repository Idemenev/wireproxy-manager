#!/bin/bash
# Собирает build/WireproxyManager.app из результата `swift build -c release`
# и подписывает его с hardened runtime без entitlements (R-01, R-22).
# Последняя строка вывода — флаги подписи для ранней проверки 1 (quickstart.md).

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PRODUCT="WireproxyManagerApp"
APP="$ROOT/build/WireproxyManager.app"
BUNDLE_ID=""
BUILD_OPTIONS=()

# `Scripts/make-app.sh test` собирает явно выделенную тестовую сборку для
# изолированных проверок: с условием WPM_TEST_BUILD, в отдельном каталоге
# сборки и с отдельным идентификатором. Рядом, в build/early-check, остаются
# заглушка и искусственная конфигурация для проверок. Обычную сборку она не
# затрагивает.
if [ "${1:-}" = test ]; then
    APP="$ROOT/build/WireproxyManagerTest.app"
    BUNDLE_ID="local.wireproxy-manager.test"
    BUILD_OPTIONS=(--scratch-path "$ROOT/.build/test-build" -Xswiftc -DWPM_TEST_BUILD)
elif [ -n "${1:-}" ]; then
    echo "usage: Scripts/make-app.sh [test]" >&2
    exit 64
fi

swift build -c release ${BUILD_OPTIONS[@]+"${BUILD_OPTIONS[@]}"} --product "$PRODUCT"
BINARY="$(swift build -c release ${BUILD_OPTIONS[@]+"${BUILD_OPTIONS[@]}"} --show-bin-path)/$PRODUCT"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$ROOT/App/Info.plist" "$APP/Contents/Info.plist"
if [ -n "$BUNDLE_ID" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist"

    # По умолчанию тестовая сборка запускает только заглушку, собранную вместе
    # с ней: её контрольная сумма записывается в Info.plist до подписи. Копии
    # заглушки и искусственной конфигурации кладутся в build/early-check.
    swift build -c release "${BUILD_OPTIONS[@]}" --product FakeWireproxy
    KIT="$ROOT/build/early-check"
    rm -rf "$KIT"
    mkdir -p "$KIT"
    cp "$(dirname "$BINARY")/FakeWireproxy" "$KIT/FakeWireproxy"
    cp "$ROOT/Tests/Fixtures/valid-single-proxy.ini" "$KIT/test-config.ini"
    # Файл конфигурации, доступный группе или остальным, приложение не принимает.
    chmod 600 "$KIT/test-config.ini"
    /usr/libexec/PlistBuddy \
        -c "Add :WPMTestStubSHA256 string $(shasum -a 256 "$KIT/FakeWireproxy" | cut -d ' ' -f 1)" \
        "$APP/Contents/Info.plist"
fi
cp "$BINARY" "$APP/Contents/MacOS/WireproxyManager"

# Локальная подпись без сертификата; `--options runtime` включает hardened runtime.
# Параметр --entitlements не передаётся: дополнительных прав у приложения нет.
codesign --force --sign - --options runtime "$APP"

echo "$APP"
codesign -dv --verbose=2 "$APP" 2>&1 | grep -o 'flags=[^ ]*'
