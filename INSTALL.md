# Wireproxy Manager v0.1.0 — установка и обновление

Сборка: тег `v0.1.0` (коммит `1339151`), `Scripts/make-app.sh` в чистом
рабочем дереве тега. Бандл `WireproxyManager.app`: `local.wireproxy-manager`,
версия 0.1.0 (1), arm64, macOS 27 и новее, локальная подпись (ad-hoc) с
hardened runtime, без entitlements. SHA-256 исполняемого файла:
`97f2de02abb59079415fcc57a675b8e08a7b48941bc9d959b00a74915c625587`.

## Что сохраняется

Данные приложения хранятся вне бандла и при установке или замене бандла не
меняются:

- настройки — домен `local.wireproxy-manager`
  (`~/Library/Preferences/local.wireproxy-manager.plist`): пути к wireproxy и
  конфигурации, адрес проверки;
- логи, запись экземпляра и блокировка — `~/Library/Application Support/WireproxyManager/`;
- исполняемый файл wireproxy и его конфигурация — на своих местах, приложение
  их только читает.

Эти файлы и каталоги не удалять и не переносить.

## Особенности

- Одновременно работает только одна копия приложения: вторая завершается и
  работающую не трогает. Поэтому старую копию нужно закрыть до запуска новой.
- Quit останавливает управляемый wireproxy: между Quit старой копии и Start в
  новой туннеля нет — обычно несколько секунд. Если через туннель работает
  Claude или браузер, на это время ничего не отправлять.
- Подпись локальная, не Developer ID: `spctl` бандл отклоняет. Это не мешает
  запуску, пока у файлов нет атрибута карантина: копировать бандл только
  командой `ditto`, без браузера, AirDrop и почты. Если карантин всё же
  появился (`xattr -p com.apple.quarantine <бандл>` выводит значение), в
  Finder: правый щелчок по приложению → Open. Gatekeeper не отключать.
- Запускать по пути (`open ~/Applications/WireproxyManager.app`): копий с
  одним идентификатором несколько (`build/…`), и `open -a` может выбрать не ту.

## Первая установка в ~/Applications

Команды — из корня репозитория `~/src/wireproxy-manager`.

1. Скопировать бандл. Работающий Manager это не затрагивает. Если
   `~/Applications/WireproxyManager.app` уже есть — это обновление (ниже).

   ```bash
   mkdir -p ~/Applications && ditto build/release/v0.1.0/WireproxyManager.app ~/Applications/WireproxyManager.app
   ```

2. Проверить копию — ожидается `valid on disk`, `satisfies its Designated
   Requirement` и `0.1.0`:

   ```bash
   codesign --verify --deep --strict --verbose=2 ~/Applications/WireproxyManager.app; /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' ~/Applications/WireproxyManager.app/Contents/Info.plist
   ```

3. Переключение (туннель прерывается на несколько секунд). В меню работающего
   Manager выбрать Quit. Убедиться, что приложения и прокси нет — вывод обеих
   команд пустой:

   ```bash
   pgrep -lx WireproxyManager
   ```

   ```bash
   lsof -nP -iTCP:8088 -iTCP:1080 -sTCP:LISTEN
   ```

4. Запустить новую копию и проверить, откуда она запущена — ожидается путь в
   `~/Applications`:

   ```bash
   open ~/Applications/WireproxyManager.app
   ```

   ```bash
   ps -o pid=,command= -p "$(pgrep -x WireproxyManager)"
   ```

5. В меню: `Process: Stopped`, Start доступна — настройки сохранились (пути
   видны в Settings…). Выбрать Start; оба прокси — `Available`. В View Logs
   видны прежние записи.

Копию в `build/` больше не запускать; она остаётся запасной. После перехода
на `~/Applications` пересборка `Scripts/make-app.sh` в репозитории
работающее приложение не затрагивает.

Автозапуск при входе — по желанию, средствами системы: System Settings →
General → Login Items → `+` → `~/Applications/WireproxyManager.app`.

## Обновление до новой версии

На примере версии `vX.Y.Z` (тег в репозитории).

1. Собрать бандл из тега в отдельном рабочем дереве — работающий бандл не
   затрагивается:

   ```bash
   WT="$(mktemp -d)/wpm" && git worktree add --detach "$WT" vX.Y.Z && (cd "$WT" && Scripts/make-app.sh) && mkdir -p build/release/vX.Y.Z && ditto "$WT/build/WireproxyManager.app" build/release/vX.Y.Z/WireproxyManager.app && git worktree remove "$WT"
   ```

2. Проверить подпись и версию новой сборки (команда шага 2 установки с путём
   `build/release/vX.Y.Z/WireproxyManager.app`).
3. Сохранить текущую копию вне `~/Applications` — для отката:

   ```bash
   mkdir -p ~/wpm-app-backup && ditto ~/Applications/WireproxyManager.app ~/wpm-app-backup/WireproxyManager-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' ~/Applications/WireproxyManager.app/Contents/Info.plist).app
   ```

4. В меню Manager — Quit; проверить командами шага 3 установки, что
   приложения и прокси нет. Бандл заменять только после этого.
5. Заменить бандл:

   ```bash
   rm -r ~/Applications/WireproxyManager.app && ditto build/release/vX.Y.Z/WireproxyManager.app ~/Applications/WireproxyManager.app
   ```

6. Запустить, проверить путь и версию (шаги 4 и 2 установки), выбрать Start.

**Откат**: Quit; проверить, что приложения и прокси нет; заменить бандл
сохранённой копией:

```bash
rm -r ~/Applications/WireproxyManager.app && ditto ~/wpm-app-backup/WireproxyManager-<версия>.app ~/Applications/WireproxyManager.app
```

Затем запустить и выбрать Start. Настройки и логи при обновлении и откате
не трогаются.
